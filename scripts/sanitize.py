#!/usr/bin/env python3
"""Copy a run log into evidence/ with identities, local paths, and query IDs removed.

Strips ANSI color codes and replaces operator usernames, account identifiers/locators,
local checkout paths, and Snowflake query IDs so evidence files are safe for public repos.
Values to remove come from CLI flags, environment variables (SANITIZE_USER,
SANITIZE_ACCOUNT_NAMES), config/demo.env (EXPECTED_ACCOUNT_LOCATOR, SNOWFLAKE_ACCOUNT),
and dcm/manifest.yml (excluding placeholders).

Usage:
  python3 scripts/sanitize.py <source_file> <evidence_name> [options]
  python3 scripts/sanitize.py --in-place-dir evidence [options]
"""

from __future__ import annotations

import argparse
import getpass
import os
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
QUERY_ID_RE = re.compile(r"\b01[0-9a-f]{6}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b", re.IGNORECASE)
CHECKOUT_PATH_RE = re.compile(r"(?:/Users/[^/\s]+|/home/<user>)/[^\s'\"`]*?DBT_PROJECT_EXAMPLE\b")


def config_value(key: str) -> str:
    config = ROOT / "config" / "demo.env"
    if config.exists():
        for line in config.read_text().splitlines():
            if line.startswith(f"{key}="):
                val = line.split("=", 1)[1].strip().strip("'\"")
                if val and not (val.startswith("<") and val.endswith(">")):
                    return val
    return ""


def collect_account_names() -> list[str]:
    names: set[str] = set()
    candidates: list[str] = []
    manifest = ROOT / "dcm" / "manifest.yml"
    if manifest.exists():
        for match in re.finditer(r"account_identifier:\s*['\"]?([A-Za-z0-9_.-]+)", manifest.read_text()):
            candidates.append(match.group(1))
    env_acct = config_value("SNOWFLAKE_ACCOUNT") or os.environ.get("SNOWFLAKE_ACCOUNT", "")
    if env_acct and not (env_acct.startswith("<") and env_acct.endswith(">")):
        candidates.append(env_acct)
    extra = os.environ.get("SANITIZE_ACCOUNT_NAMES", "")
    candidates.extend(n.strip() for n in extra.split(",") if n.strip())
    for org_account in candidates:
        if not org_account or org_account.startswith("<"):
            continue
        names.add(org_account)
        if "-" in org_account:
            org, acct = org_account.split("-", 1)
            names.update({org_account.replace("-", ".", 1), org, acct})
    return sorted(names, key=len, reverse=True)


def sanitize(text: str, user: str, account: str, account_names: list[str]) -> str:
    text = ANSI.sub("", text)
    text = text.replace(str(ROOT), "<repo>")
    text = CHECKOUT_PATH_RE.sub("<repo>", text)
    text = re.sub(r"/Users/[^/\s]+/", "/home/<user>/", text)
    for name in account_names:
        if name:
            text = re.sub(re.escape(name), "<ACCOUNT_NAME>", text, flags=re.IGNORECASE)
    if account and not account.startswith("<"):
        text = re.sub(rf"\b{re.escape(account)}\b", "<ACCOUNT>", text, flags=re.IGNORECASE)
    if user:
        text = re.sub(rf"\b{re.escape(user)}\b", "DEMO_OPERATOR", text, flags=re.IGNORECASE)

    seen_qids: dict[str, str] = {}

    def replace_qid(match: re.Match[str]) -> str:
        raw = match.group(0).lower()
        if raw not in seen_qids:
            seen_qids[raw] = f"00000000-0000-0000-0000-{len(seen_qids) + 1:012d}"
        return seen_qids[raw]

    text = QUERY_ID_RE.sub(replace_qid, text)
    return text


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("source", nargs="?", type=Path)
    parser.add_argument("name", nargs="?", help="file name to write under evidence/")
    parser.add_argument("--in-place-dir", type=Path, help="re-sanitize every file in this directory")
    parser.add_argument("--user", default=os.environ.get("SANITIZE_USER") or getpass.getuser().upper())
    parser.add_argument("--account", default=config_value("EXPECTED_ACCOUNT_LOCATOR"))
    parser.add_argument("--account-name", action="append", default=collect_account_names())
    args = parser.parse_args()

    if args.in_place_dir:
        files = sorted(p for p in args.in_place_dir.rglob("*") if p.is_file())
        changed = 0
        for p in files:
            raw = p.read_text(errors="replace")
            cleaned = sanitize(raw, args.user, args.account, args.account_name)
            if cleaned != raw:
                p.write_text(cleaned)
                changed += 1
        print(f"sanitized {len(files)} file(s) in {args.in_place_dir} ({changed} updated)")
        return

    if not args.source or not args.name:
        parser.error("provide <source> <name> or --in-place-dir <dir>")

    text = sanitize(args.source.read_text(errors="replace"), args.user, args.account, args.account_name)
    target = ROOT / "evidence" / args.name
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text)
    print(f"evidence/{args.name} ({len(text.splitlines())} lines)")


if __name__ == "__main__":
    main()
