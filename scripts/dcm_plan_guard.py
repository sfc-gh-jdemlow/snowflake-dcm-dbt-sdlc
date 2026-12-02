#!/usr/bin/env python3
"""Block DCM plans that would destroy data or protection.

Reads plan_result.json (written by `snow dcm plan --save-output`) and exits non-zero when
the changeset would:

  * DROP a data-bearing object (database, schema, table, dynamic table, stage),
  * remove a column from a table (a rename is planned as remove + add, so it is caught too),
  * remove a masking policy from a column,
  * remove a row access policy from a table.

Everything else (creates, added columns, comments, grants, tags, DMF attachments) passes.
Revoked grants and column type changes are reported for review but do not block; a revoked
ON FUTURE grant paired with an added INHERITED ON ALL grant on the same container and privilege
is reported as GRANT_REPLACED.
An intentional, reviewed removal can be let through with --allow, for example
--allow 'COLUMN:*.RAW.CUSTOMERS.SEGMENT' or --allow 'UNROW:*.RAW.CUSTOMERS' (shell-style globs,
case-insensitive), or with --allow-file, one pattern per line. The workflows pass --allow-file
dcm/guard_allow.txt only when the pull request carries the allow-destructive label, so a removal
needs both a reviewed entry in dcm/ (CODEOWNERS) and an explicit label on that one PR.

--summary-md writes the same verdict as markdown for pull request comments and job summaries.

Exit codes: 0 = safe, 1 = blocked change found, 2 = plan missing, unreadable, or failed.

Plan format (DCM Projects, verified on Snowflake CLI 3.34): {"status": "SUCCESSFUL",
"changeset": [{"type": "CREATE|ALTER|DROP", "object_id": {"domain", "fqn", ...},
"changes": [{"kind": "set|added|removed|collection|nested", ...}]}]}. Columns, tags, grants,
and expectations are "collection" changes. scripts/tests/test_dcm_plan_guard.py pins this
behavior against plans captured from this demo.
"""

from __future__ import annotations

import argparse
import fnmatch
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterator

PROTECTED_DOMAINS = {
    "DATABASE", "SCHEMA", "TABLE", "DYNAMIC_TABLE", "ICEBERG_TABLE", "STAGE",
    "SEMANTIC_VIEW", "STREAMLIT",
}
TABLE_DOMAINS = {"TABLE", "DYNAMIC_TABLE", "ICEBERG_TABLE"}
REMOVAL_KINDS = {"REMOVED", "DROPPED", "DELETED", "REMOVE", "DROP", "UNSET"}
SUCCESS_STATUSES = {"SUCCESSFUL", "SUCCESS", "SUCCEEDED", "OK"}


@dataclass(frozen=True)
class Change:
    op: str
    domain: str
    fqn: str
    changes: list


@dataclass(frozen=True)
class Finding:
    kind: str  # DROP_OBJECT | DROP_COLUMN | MASKING_REMOVED | ROW_ACCESS_REMOVED | GRANT_REVOKED | GRANT_REPLACED | TYPE_CHANGE
    target: str
    detail: str
    blocking: bool


def _upper(value: Any) -> str:
    return str(value or "").strip().upper()


def _unquote(fqn: str) -> str:
    return fqn.replace('"', "")


def _item_label(item_id: Any) -> str:
    if isinstance(item_id, dict):
        return str(item_id.get("desc") or item_id.get("name") or json.dumps(item_id, sort_keys=True))
    return str(item_id)


def iter_changes(plan: Any) -> Iterator[Change]:
    """Top-level object changes from plan["changeset"]."""
    for entry in plan.get("changeset", []) if isinstance(plan, dict) else []:
        object_id = entry.get("object_id") or {}
        yield Change(
            op=_upper(entry.get("type")),
            domain=_upper(object_id.get("domain")),
            fqn=_unquote(str(object_id.get("fqn") or object_id.get("name") or "?")),
            changes=entry.get("changes") or [],
        )


def iter_collection(changes: list, name: str) -> Iterator[dict]:
    """Item changes of the named collection (e.g. 'columns', 'grants') at this level."""
    for change in changes:
        if change.get("kind") == "collection" and change.get("collection_name") == name:
            yield from change.get("changes") or []


def column_findings(change: Change, allow: list[str]) -> Iterator[Finding]:
    for column in iter_collection(change.changes, "columns"):
        name = _item_label(column.get("item_id"))
        target = f"{change.fqn}.{name}"
        if _upper(column.get("kind")) in REMOVAL_KINDS:
            yield Finding("DROP_COLUMN", target, f"column {name} removed from {change.fqn} (data in it is lost)",
                          not _allowed("COLUMN", target, allow))
            continue
        for attribute in column.get("changes") or []:
            attr = attribute.get("attribute_name")
            kind = _upper(attribute.get("kind"))
            if attr == "masking_policy" and kind in REMOVAL_KINDS:
                yield Finding("MASKING_REMOVED", target, f"masking policy removed from {target}",
                              not _allowed("UNMASK", target, allow))
            if attr == "datatype" and _upper(column.get("kind")) != "ADDED":
                before = attribute.get("old_value", attribute.get("from", attribute.get("previous_value")))
                after = attribute.get("value", attribute.get("new_value", attribute.get("to")))
                yield Finding("TYPE_CHANGE", target, f"{target}: datatype {before} -> {after}", False)


def row_access_findings(change: Change, allow: list[str]) -> Iterator[Finding]:
    """Detect row access policy detachment on a table ALTER."""
    for entry in change.changes:
        attr = str(entry.get("attribute_name") or "").lower()
        kind = _upper(entry.get("kind"))
        if attr in {"row_access_policy", "row_access_policies"}:
            if kind in REMOVAL_KINDS or (kind in {"SET", "CHANGED"} and not entry.get("value")):
                yield Finding("ROW_ACCESS_REMOVED", change.fqn,
                              f"row access policy removed from {change.fqn}",
                              not _allowed("UNROW", change.fqn, allow))
        elif kind == "COLLECTION" and str(entry.get("collection_name") or "").lower() in {"row_access_policy", "row_access_policies"}:
            for item in entry.get("changes") or []:
                if _upper(item.get("kind")) in REMOVAL_KINDS:
                    yield Finding("ROW_ACCESS_REMOVED", change.fqn,
                                  f"row access policy {_item_label(item.get('item_id'))} removed from {change.fqn}",
                                  not _allowed("UNROW", change.fqn, allow))


def _grant_scope_key(item_id: Any, inherited: bool) -> tuple[str, str] | None:
    """Normalize a FUTURE or INHERITED grant target into (domain, container) for pairing."""
    if isinstance(item_id, dict):
        desc = _upper(item_id.get("desc"))
        domain = _upper(item_id.get("securable_object_domain"))
        scope = _upper(item_id.get("securable_object_scope") or item_id.get("securable_object_name"))
        if inherited and desc.startswith("INHERITED ON ALL") and domain and scope:
            return (domain.rstrip("S"), scope)
        if not inherited and "FUTURE" in desc and domain and scope:
            return (domain.rstrip("S"), scope)
    desc = _upper(_item_label(item_id))
    pattern = r"INHERITED\s+ON\s+ALL\s+([A-Z_ ]+?)\s+IN\s+(?:SCHEMA|DATABASE|ACCOUNT)\s+(\S+)" if inherited \
        else r"ON\s+FUTURE\s+([A-Z_ ]+?)\s+IN\s+(?:SCHEMA|DATABASE|ACCOUNT)\s+(\S+)"
    m = re.search(pattern, desc)
    if m:
        return (m.group(1).strip().replace(" ", "_").rstrip("S"), _unquote(m.group(2)))
    return None


def _grant_privileges(grant: dict, kinds: set[str] | None = None) -> set[str]:
    privs: set[str] = set()
    for priv in iter_collection(grant.get("changes") or [], "privileges"):
        if kinds is None or _upper(priv.get("kind")) in kinds:
            item = priv.get("item_id")
            name = _upper(item.get("privilege") if isinstance(item, dict) else item)
            if name:
                privs.add(name)
    return privs


def grant_findings(change: Change) -> Iterator[Finding]:
    grants = list(iter_collection(change.changes, "grants"))
    added_inherited: set[tuple[str, str, str]] = set()
    for grant in grants:
        if _upper(grant.get("kind")) in {"ADDED", "CHANGED"}:
            key = _grant_scope_key(grant.get("item_id"), inherited=True)
            if key:
                for priv in _grant_privileges(grant, {"ADDED"}):
                    added_inherited.add((priv, key[0], key[1]))

    for grant in grants:
        label = _item_label(grant.get("item_id"))
        future_key = _grant_scope_key(grant.get("item_id"), inherited=False)
        if _upper(grant.get("kind")) in REMOVAL_KINDS:
            removed_privs = _grant_privileges(grant)
            if future_key and (
                (removed_privs and all((p, future_key[0], future_key[1]) in added_inherited for p in removed_privs))
                or (not removed_privs and any(k[1:] == future_key for k in added_inherited))
            ):
                yield Finding("GRANT_REPLACED", change.fqn,
                              f"{change.domain} {change.fqn}: future grant {label} replaced by INHERITED grant", False)
            else:
                yield Finding("GRANT_REVOKED", change.fqn, f"{change.domain} {change.fqn}: grant {label} revoked", False)
            continue
        for privilege in iter_collection(grant.get("changes") or [], "privileges"):
            if _upper(privilege.get("kind")) in REMOVAL_KINDS:
                priv_item = privilege.get("item_id")
                priv_name = _upper(priv_item.get("privilege") if isinstance(priv_item, dict) else priv_item)
                if future_key and (priv_name, future_key[0], future_key[1]) in added_inherited:
                    yield Finding("GRANT_REPLACED", change.fqn,
                                  f"{change.domain} {change.fqn}: {priv_name} {label} replaced by INHERITED grant", False)
                else:
                    yield Finding("GRANT_REVOKED", change.fqn,
                                  f"{change.domain} {change.fqn}: {_item_label(priv_item)} {label} revoked", False)


def _allowed(kind: str, target: str, allow: list[str]) -> bool:
    candidate = f"{kind}:{target}".upper()
    return any(fnmatch.fnmatchcase(candidate, pattern.upper()) for pattern in allow)


def evaluate(plan: Any, allow: list[str]) -> tuple[list[Change], list[Finding]]:
    changes = list(iter_changes(plan))
    findings: list[Finding] = []
    for change in changes:
        if change.op == "DROP" and change.domain in PROTECTED_DOMAINS:
            target = f"{change.domain}:{change.fqn}"
            findings.append(Finding("DROP_OBJECT", target, f"DROP {change.domain} {change.fqn}",
                                    not _allowed("DROP", f"{change.domain}:{change.fqn}", allow)))
        if change.domain in TABLE_DOMAINS and change.op == "ALTER":
            findings.extend(column_findings(change, allow))
            findings.extend(row_access_findings(change, allow))
        findings.extend(grant_findings(change))
    return changes, findings


def find_plan_file(path: Path) -> Path:
    if path.is_file():
        return path
    for candidate in ("plan_result.json", "plan/plan_result.json"):
        if (path / candidate).is_file():
            return path / candidate
    raise FileNotFoundError(f"no plan_result.json under {path}")


def read_allow_file(path: Path) -> list[str]:
    """One --allow pattern per line; blank lines and # comments are ignored."""
    patterns = []
    for line in path.read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            patterns.append(line)
    return patterns


def finding_tag(finding: Finding) -> str:
    if finding.blocking:
        return "BLOCK"
    return "ALLOW" if finding.kind in {"DROP_OBJECT", "DROP_COLUMN", "MASKING_REMOVED", "ROW_ACCESS_REMOVED"} else "INFO"


def summary_markdown(title: str, project: str, changes: list[Change], findings: list[Finding],
                     verdict: str, error: str = "") -> str:
    lines = [f"### {title}: {verdict}", ""]
    lines.append(f"Project `{project}`. " + (f"Plan failed: `{error[:600]}`" if error else
                 f"{len(changes)} entit{'y' if len(changes) == 1 else 'ies'} change"
                 + ("" if changes else " (definitions match Snowflake: no drift)") + "."))
    if changes:
        counts: dict[tuple[str, str], int] = {}
        for change in changes:
            counts[(change.op, change.domain)] = counts.get((change.op, change.domain), 0) + 1
        lines += ["", "| Operation | Object type | Count |", "| --- | --- | --- |"]
        lines += [f"| {op} | {domain} | {n} |" for (op, domain), n in sorted(counts.items())]
    if findings:
        lines += ["", "Guard findings:", ""]
        lines += [f"- **{finding_tag(f)}** {f.kind}: {f.detail}" for f in findings]
    if changes:
        lines += ["", "<details><summary>Objects in the changeset</summary>", ""]
        lines += [f"- {c.op} {c.domain} `{c.fqn}`" for c in changes]
        lines += ["", "</details>"]
    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("plan", help="plan_result.json, or the dcm/out directory written by --save-output")
    parser.add_argument("--allow", action="append", default=[],
                        help="glob of an accepted removal: COLUMN:<db.schema.table.col>, DROP:<DOMAIN>:<fqn>, "
                             "UNMASK:<db.schema.table.col>, UNROW:<db.schema.table>")
    parser.add_argument("--allow-file", help="file with one --allow pattern per line (# comments allowed)")
    parser.add_argument("--summary-md", help="also write the verdict as markdown to this file")
    parser.add_argument("--title", default="DCM plan", help="heading of the markdown summary")
    parser.add_argument("--quiet", action="store_true", help="print only the verdict line")
    args = parser.parse_args(argv)

    allow = list(args.allow)
    if args.allow_file:
        try:
            allow += read_allow_file(Path(args.allow_file))
        except OSError as exc:
            print(f"dcm_plan_guard: cannot read --allow-file: {exc}", file=sys.stderr)
            return 2

    def write_summary(text: str) -> None:
        if args.summary_md:
            Path(args.summary_md).parent.mkdir(parents=True, exist_ok=True)
            Path(args.summary_md).write_text(text)

    try:
        plan_file = find_plan_file(Path(args.plan))
        plan = json.loads(plan_file.read_text())
    except (OSError, ValueError) as exc:
        print(f"dcm_plan_guard: cannot read plan: {exc}", file=sys.stderr)
        write_summary(summary_markdown(args.title, "?", [], [], "NO PLAN", str(exc)))
        return 2

    project = plan.get("metadata", {}).get("project_name", "?") if isinstance(plan, dict) else "?"
    status = _upper(plan.get("status") if isinstance(plan, dict) else "")
    if status not in SUCCESS_STATUSES:
        error = str(plan.get("error") if isinstance(plan, dict) else "")
        print(f"dcm_plan_guard: plan status {status or 'UNKNOWN'}: {error}", file=sys.stderr)
        write_summary(summary_markdown(args.title, project, [], [], f"PLAN {status or 'UNKNOWN'}", error or status))
        return 2

    changes, findings = evaluate(plan, allow)
    blocking = [f for f in findings if f.blocking]

    if not args.quiet:
        counts: dict[str, int] = {}
        for change in changes:
            key = f"{change.op:<6} {change.domain}"
            counts[key] = counts.get(key, 0) + 1
        print(f"dcm_plan_guard: {plan_file} (project {project})")
        print(f"  {len(changes)} entit{'y' if len(changes) == 1 else 'ies'} change"
              + ("" if changes else " (definitions match Snowflake: no drift)"))
        for key in sorted(counts):
            print(f"    {counts[key]:>4}  {key}")
        for finding in findings:
            print(f"  [{finding_tag(finding):<5}] {finding.kind}: {finding.detail}")

    if blocking:
        write_summary(summary_markdown(args.title, project, changes, findings, f"BLOCKED ({len(blocking)} destructive)"))
        print(f"dcm_plan_guard: BLOCKED ({len(blocking)} destructive change(s)). Ship additive changes first; "
              "remove columns or objects in a later, reviewed release with --allow.")
        return 1
    write_summary(summary_markdown(args.title, project, changes, findings, "PASS" if changes else "PASS, no changes"))
    print("dcm_plan_guard: PASS (no destructive changes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
