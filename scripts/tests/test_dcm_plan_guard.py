"""Unit tests for scripts/dcm_plan_guard.py.

Fixtures are real `snow dcm plan --save-output` results captured from this demo (user and
query IDs replaced). Mutations below reuse the captured structure, so the tests pin the guard
to the plan format DCM actually emits rather than to a guessed one.

Run: make test-guard   (or: python3 -m unittest discover -s scripts/tests -v)
"""

from __future__ import annotations

import copy
import io
import json
import sys
import unittest
from contextlib import redirect_stdout, redirect_stderr
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import dcm_plan_guard as guard  # noqa: E402

FIXTURES = HERE / "fixtures"


def load(name: str) -> dict:
    return json.loads((FIXTURES / name).read_text())


def run_guard(plan: dict, *extra: str) -> tuple[int, str]:
    path = FIXTURES / "_tmp_plan.json"
    path.write_text(json.dumps(plan))
    out, err = io.StringIO(), io.StringIO()
    try:
        with redirect_stdout(out), redirect_stderr(err):
            code = guard.main([str(path), *extra])
    finally:
        path.unlink(missing_ok=True)
    return code, out.getvalue() + err.getvalue()


def customers_table_change(plan: dict) -> dict:
    for entry in plan["changeset"]:
        if entry["object_id"]["domain"] == "TABLE" and entry["object_id"]["fqn"].endswith('"CUSTOMERS"'):
            return entry
    raise AssertionError("CUSTOMERS table not in fixture")


class RealPlans(unittest.TestCase):
    def test_r1_initial_plan_passes(self):
        code, output = run_guard(load("plan_r1_initial.json"))
        self.assertEqual(code, 0, output)
        self.assertIn("27 entities change", output)
        self.assertIn("PASS", output)

    def test_every_r1_change_is_parsed(self):
        changes, findings = guard.evaluate(load("plan_r1_initial.json"), [])
        self.assertEqual(len(changes), 27)
        self.assertTrue(all(c.op in {"CREATE", "ALTER"} for c in changes))
        self.assertFalse([f for f in findings if f.blocking])

    def test_r2_added_column_passes(self):
        """Step 3: LOYALTY_TIER added at the end of RAW.CUSTOMERS plus a custom DMF."""
        plan = load("plan_r2_loyalty_tier.json")
        code, output = run_guard(plan)
        self.assertEqual(code, 0, output)
        table = customers_table_change(plan)
        self.assertEqual(table["type"], "ALTER")
        columns = next(c for c in table["changes"] if c.get("collection_name") == "columns")
        self.assertEqual([(c["kind"], c["item_id"]) for c in columns["changes"]], [("added", "LOYALTY_TIER")])

    def test_f1_rename_as_drop_and_add_is_blocked(self):
        """F1: DCM plans a rename-by-moving-the-column as 'added SEGMENT, removed CUSTOMER_SEGMENT'
        and reports 0 drops; the guard is what stops the silent data loss."""
        plan = load("plan_f1_rename_drop_add.json")
        code, output = run_guard(plan)
        self.assertEqual(code, 1, output)
        self.assertIn("DROP_COLUMN: column CUSTOMER_SEGMENT removed", output)
        self.assertFalse([c for c in plan["changeset"] if c["type"] == "DROP"],
                         "DCM reports no DROP entity for a removed column; only the column diff shows it")

    def test_f1_reviewed_contract_release_can_be_allowed(self):
        plan = load("plan_f1_rename_drop_add.json")
        code, output = run_guard(plan, "--allow", "COLUMN:*.RAW.CUSTOMERS.CUSTOMER_SEGMENT")
        self.assertEqual(code, 0, output)


class SyntheticFromRealStructure(unittest.TestCase):
    """Destructive variants built from the captured r1 structure."""

    def alter_customers(self, column_change: dict) -> dict:
        plan = load("plan_r1_initial.json")
        table = copy.deepcopy(customers_table_change(plan))
        table["type"] = "ALTER"
        table["changes"] = [{"kind": "collection", "collection_name": "columns", "id_label": "name",
                             "changes": [column_change]}]
        plan["changeset"] = [table]
        return plan

    def test_removed_column_blocks(self):
        code, output = run_guard(self.alter_customers({"kind": "removed", "item_id": "CUSTOMER_SEGMENT"}))
        self.assertEqual(code, 1, output)
        self.assertIn("DROP_COLUMN", output)

    def test_removed_column_can_be_allowed(self):
        plan = self.alter_customers({"kind": "removed", "item_id": "CUSTOMER_SEGMENT"})
        code, output = run_guard(plan, "--allow", "COLUMN:*.RAW.CUSTOMERS.CUSTOMER_SEGMENT")
        self.assertEqual(code, 0, output)
        self.assertIn("[ALLOW] DROP_COLUMN", output)

    def test_added_column_passes(self):
        added = {"kind": "added", "item_id": "LOYALTY_TIER",
                 "changes": [{"kind": "set", "attribute_name": "datatype", "value": "VARCHAR(20)"}]}
        code, output = run_guard(self.alter_customers(added))
        self.assertEqual(code, 0, output)

    def test_masking_removal_blocks(self):
        unmask = {"kind": "changed", "item_id": "EMAIL",
                  "changes": [{"kind": "removed", "attribute_name": "masking_policy"}]}
        code, output = run_guard(self.alter_customers(unmask))
        self.assertEqual(code, 1, output)
        self.assertIn("MASKING_REMOVED", output)

    def test_row_access_removal_blocks(self):
        plan = load("plan_r1_initial.json")
        table = copy.deepcopy(customers_table_change(plan))
        table["type"] = "ALTER"
        table["changes"] = [{"kind": "removed", "attribute_name": "row_access_policy"}]
        plan["changeset"] = [table]
        code, output = run_guard(plan)
        self.assertEqual(code, 1, output)
        self.assertIn("ROW_ACCESS_REMOVED", output)

    def test_row_access_removal_can_be_allowed(self):
        plan = load("plan_r1_initial.json")
        table = copy.deepcopy(customers_table_change(plan))
        table["type"] = "ALTER"
        table["changes"] = [{"kind": "removed", "attribute_name": "row_access_policy"}]
        plan["changeset"] = [table]
        code, output = run_guard(plan, "--allow", "UNROW:*.RAW.CUSTOMERS")
        self.assertEqual(code, 0, output)
        self.assertIn("[ALLOW] ROW_ACCESS_REMOVED", output)

    def test_future_to_inherited_grant_swap_is_reported_as_replaced(self):
        plan = load("plan_r1_initial.json")
        plan["changeset"] = [{
            "type": "ALTER",
            "object_id": {"domain": "DATABASE_ROLE", "name": '"MARTS_READ"',
                          "fqn": '"DBT_PROJECT_EXAMPLE_DEV"."MARTS_READ"'},
            "changes": [{
                "kind": "collection",
                "collection_name": "grants",
                "id_label": "grant",
                "changes": [
                    {
                        "kind": "removed",
                        "item_id": {"desc": "ON FUTURE TABLES IN SCHEMA DBT_PROJECT_EXAMPLE_DEV.MARTS",
                                    "securable_object_domain": "TABLE",
                                    "securable_object_scope": "DBT_PROJECT_EXAMPLE_DEV.MARTS"},
                        "changes": [{"kind": "collection", "collection_name": "privileges",
                                     "changes": [{"kind": "removed", "item_id": {"privilege": "SELECT"}}]}],
                    },
                    {
                        "kind": "added",
                        "item_id": {"desc": "INHERITED ON ALL TABLES IN SCHEMA DBT_PROJECT_EXAMPLE_DEV.MARTS",
                                    "securable_object_domain": "TABLE",
                                    "securable_object_scope": "DBT_PROJECT_EXAMPLE_DEV.MARTS"},
                        "changes": [{"kind": "collection", "collection_name": "privileges",
                                     "changes": [{"kind": "added", "item_id": {"privilege": "SELECT"}}]}],
                    },
                ],
            }],
        }]
        code, output = run_guard(plan)
        self.assertEqual(code, 0, output)
        self.assertIn("GRANT_REPLACED", output)
        self.assertNotIn("GRANT_REVOKED", output)

    def test_standalone_grant_revoke_still_reported(self):
        plan = load("plan_r1_initial.json")
        plan["changeset"] = [{
            "type": "ALTER",
            "object_id": {"domain": "DATABASE_ROLE", "name": '"MARTS_READ"',
                          "fqn": '"DBT_PROJECT_EXAMPLE_DEV"."MARTS_READ"'},
            "changes": [{
                "kind": "collection",
                "collection_name": "grants",
                "id_label": "grant",
                "changes": [{
                    "kind": "removed",
                    "item_id": {"desc": "ON FUTURE TABLES IN SCHEMA DBT_PROJECT_EXAMPLE_DEV.MARTS",
                                "securable_object_domain": "TABLE",
                                "securable_object_scope": "DBT_PROJECT_EXAMPLE_DEV.MARTS"},
                }],
            }],
        }]
        code, output = run_guard(plan)
        self.assertEqual(code, 0, output)
        self.assertIn("GRANT_REVOKED", output)

    def test_drop_table_blocks(self):
        plan = load("plan_r1_initial.json")
        table = copy.deepcopy(customers_table_change(plan))
        table["type"] = "DROP"
        table["changes"] = []
        plan["changeset"] = [table]
        code, output = run_guard(plan)
        self.assertEqual(code, 1, output)
        self.assertIn("DROP TABLE", output)

    def test_drop_semantic_view_blocks_accidental_initial_deployment(self):
        plan = load("plan_r1_initial.json")
        plan["changeset"] = [{
            "type": "DROP",
            "object_id": {"domain": "SEMANTIC_VIEW", "name": '"TICKET_SALES_ANALYTICS"',
                          "fqn": '"DBT_PROJECT_EXAMPLE_PROD"."SERVE"."TICKET_SALES_ANALYTICS"'},
            "changes": [],
        }]
        code, output = run_guard(plan)
        self.assertEqual(code, 1, output)
        self.assertIn("DROP SEMANTIC_VIEW", output)

    def test_drop_streamlit_blocks(self):
        plan = load("plan_r1_initial.json")
        plan["changeset"] = [{
            "type": "DROP",
            "object_id": {"domain": "STREAMLIT", "name": '"REVENUE_APP"',
                          "fqn": '"DBT_PROJECT_EXAMPLE_PROD"."SERVE"."REVENUE_APP"'},
            "changes": [],
        }]
        code, output = run_guard(plan)
        self.assertEqual(code, 1, output)
        self.assertIn("DROP STREAMLIT", output)

    def test_drop_role_is_not_data_loss(self):
        plan = load("plan_r1_initial.json")
        role = copy.deepcopy(next(c for c in plan["changeset"] if c["object_id"]["domain"] == "ROLE"))
        role["type"] = "DROP"
        plan["changeset"] = [role]
        code, output = run_guard(plan)
        self.assertEqual(code, 0, output)

    def test_empty_changeset_reports_no_drift(self):
        plan = load("plan_r1_initial.json")
        plan["changeset"] = []
        code, output = run_guard(plan)
        self.assertEqual(code, 0, output)
        self.assertIn("no drift", output)

    def test_failed_plan_exits_2(self):
        plan = load("plan_r1_initial.json")
        plan["status"] = "PLAN_FAILED"
        plan["error"] = "simulated"
        code, output = run_guard(plan)
        self.assertEqual(code, 2, output)


class ReviewedOverrides(unittest.TestCase):
    """--allow-file: what the allow-destructive PR label switches on in the workflows."""

    def setUp(self):
        self.allow_file = FIXTURES / "_tmp_guard_allow.txt"

    def tearDown(self):
        self.allow_file.unlink(missing_ok=True)

    def test_allow_file_lets_a_reviewed_removal_through(self):
        self.allow_file.write_text("# contract release: SEGMENT replaces CUSTOMER_SEGMENT\n\n"
                                   "COLUMN:*.RAW.CUSTOMERS.CUSTOMER_SEGMENT  # reviewed\n")
        code, output = run_guard(load("plan_f1_rename_drop_add.json"), "--allow-file", str(self.allow_file))
        self.assertEqual(code, 0, output)
        self.assertIn("[ALLOW] DROP_COLUMN", output)

    def test_allow_file_with_other_patterns_still_blocks(self):
        self.allow_file.write_text("COLUMN:*.RAW.TICKET_SALES.SALES_CHANNEL\n")
        code, output = run_guard(load("plan_f1_rename_drop_add.json"), "--allow-file", str(self.allow_file))
        self.assertEqual(code, 1, output)

    def test_missing_allow_file_exits_2(self):
        code, output = run_guard(load("plan_f1_rename_drop_add.json"), "--allow-file", str(self.allow_file))
        self.assertEqual(code, 2, output)
        self.assertIn("cannot read --allow-file", output)


class MarkdownSummary(unittest.TestCase):
    """--summary-md: the text posted on pull requests and in job summaries."""

    def setUp(self):
        self.summary = FIXTURES / "_tmp_summary.md"

    def tearDown(self):
        self.summary.unlink(missing_ok=True)

    def test_r1_summary_lists_counts_and_verdict(self):
        code, _ = run_guard(load("plan_r1_initial.json"), "--summary-md", str(self.summary), "--title", "PROD plan")
        text = self.summary.read_text()
        self.assertEqual(code, 0)
        self.assertTrue(text.startswith("### PROD plan: PASS"), text)
        self.assertIn("27 entities change", text)
        self.assertIn("| CREATE | TABLE | 2 |", text)

    def test_blocked_summary_names_the_finding(self):
        code, _ = run_guard(load("plan_f1_rename_drop_add.json"), "--summary-md", str(self.summary))
        text = self.summary.read_text()
        self.assertEqual(code, 1)
        self.assertIn("BLOCKED (1 destructive)", text)
        self.assertIn("**BLOCK** DROP_COLUMN", text)

    def test_empty_plan_summary_reports_no_drift(self):
        plan = load("plan_r1_initial.json")
        plan["changeset"] = []
        code, _ = run_guard(plan, "--summary-md", str(self.summary))
        self.assertEqual(code, 0)
        self.assertIn("PASS, no changes", self.summary.read_text())
        self.assertIn("no drift", self.summary.read_text())

    def test_failed_plan_summary_carries_the_error(self):
        plan = load("plan_r1_initial.json")
        plan["status"] = "PLAN_FAILED"
        plan["error"] = "cannot change column PURCHASE_AMOUNT"
        code, _ = run_guard(plan, "--summary-md", str(self.summary))
        self.assertEqual(code, 2)
        self.assertIn("PLAN PLAN_FAILED", self.summary.read_text())
        self.assertIn("cannot change column", self.summary.read_text())


if __name__ == "__main__":
    unittest.main()
