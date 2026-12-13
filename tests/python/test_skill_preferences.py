"""Table-driven and fixture tests for ``skill_preferences``."""

from __future__ import annotations

import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "lib" / "python"))

import skill_preferences as prefs  # noqa: E402

FIXTURES = ROOT / "tests" / "fixtures" / "skill-preferences"


class TestPreferenceParsingAndModes(unittest.TestCase):
    def test_case_insensitive_last_wins(self) -> None:
        text = "\n".join(
            (
                "# Preferences",
                "- Tool Call Guard: remind",
                "- tool call guard: off",
                "- TOOL CALL GUARD: `block`",
            )
        )
        parsed = prefs.parse_preferences(text)
        self.assertEqual(parsed["tool call guard"], "block")

    def test_normalize_mode_table(self) -> None:
        cases = (
            ("off", "off"),
            ("OFF", "off"),
            ("remind", "remind"),
            ("`Remind`", "remind"),
            ("block", "block"),
            ("deny", "block"),
            ("DENY", "block"),
            ("`deny`", "block"),
            ("unknown", None),
            ("", None),
            (None, None),
        )
        for raw, expected in cases:
            with self.subTest(raw=raw):
                self.assertEqual(prefs.normalize_mode(raw), expected)


class TestPreferencePrecedenceTable(unittest.TestCase):
    def test_every_precedence_layer_and_missing_layers(self) -> None:
        active_skill = str(FIXTURES / "active-skills" / "guard-skill")
        user_dir = str(FIXTURES / "user-skills")
        project_dir = str(FIXTURES / "project")
        managed_json = (FIXTURES / "managed-modes.json").read_text(encoding="utf-8")
        missing_dir = str(FIXTURES / "does-not-exist")

        # Table: (label, managed, project_dir, user_dir, skill_dir, fallback, expected_raw, expected_mode)
        cases = (
            (
                "all-missing-falls-back-to-default",
                {},
                missing_dir,
                missing_dir,
                missing_dir,
                "remind",
                "remind",
                "remind",
            ),
            (
                "defaults-only",
                {},
                missing_dir,
                missing_dir,
                active_skill,
                "off",
                "block",
                "block",
            ),
            (
                "user-overrides-defaults",
                {},
                missing_dir,
                user_dir,
                active_skill,
                "remind",
                "off",
                "off",
            ),
            (
                "project-overrides-user-and-aliases-deny-to-block",
                {},
                project_dir,
                user_dir,
                active_skill,
                "remind",
                "deny",
                "block",
            ),
            (
                "project-without-user-still-wins",
                {},
                project_dir,
                missing_dir,
                active_skill,
                "remind",
                "deny",
                "block",
            ),
            (
                "managed-json-overrides-project",
                managed_json,
                project_dir,
                user_dir,
                active_skill,
                "off",
                "remind",
                "remind",
            ),
            (
                "managed-skill-wide-string-overrides-all",
                {"guard-skill": "off"},
                project_dir,
                user_dir,
                active_skill,
                "block",
                "off",
                "off",
            ),
            (
                "managed-compound-key-overrides-all",
                {"guard-skill/tool call guard": "deny"},
                project_dir,
                user_dir,
                active_skill,
                "off",
                "deny",
                "block",
            ),
        )

        for (
            label,
            managed,
            proj,
            user,
            skill_d,
            fallback,
            expected_raw,
            expected_mode,
        ) in cases:
            with self.subTest(case=label):
                got_raw = prefs.get(
                    "guard-skill",
                    "Tool call guard",
                    project_dir=proj,
                    home=missing_dir,
                    skills_dir=user,
                    skill_dir=skill_d,
                    managed=managed,
                    default=fallback,
                )
                got_mode = prefs.get_mode(
                    "guard-skill",
                    "Tool call guard",
                    project_dir=proj,
                    home=missing_dir,
                    skills_dir=user,
                    skill_dir=skill_d,
                    managed=managed,
                    default=fallback,
                )
                self.assertEqual(got_raw, expected_raw)
                self.assertEqual(got_mode, expected_mode)


class TestSchemaValidationFixtures(unittest.TestCase):
    def test_valid_user_and_project_fixtures_pass(self) -> None:
        issues = prefs.validate_active_skills(
            str(FIXTURES / "active-skills"),
            project_skills_dir=str(FIXTURES / "project" / ".agents" / "skills"),
            user_skills_dir=str(FIXTURES / "user-skills"),
        )
        self.assertEqual(issues, ())

    def test_invalid_user_fixture_flags_missing_stale_changed_and_invalid(self) -> None:
        issues = prefs.validate_active_skills(
            str(FIXTURES / "active-skills"),
            user_skills_dir=str(FIXTURES / "user-invalid"),
        )
        by_code_key = {(issue.code, issue.key.lower()) for issue in issues}
        self.assertIn(("missing_required", "approval owner"), by_code_key)
        self.assertIn(("stale_key", "legacy push flag"), by_code_key)
        self.assertIn(("stale_key", "unknown typo"), by_code_key)
        self.assertIn(("changed_default", "tool call guard"), by_code_key)
        self.assertIn(("invalid_value", "strict level"), by_code_key)

        removed_issue = next(
            i for i in issues if i.code == "stale_key" and i.key.lower() == "legacy push flag"
        )
        unknown_issue = next(
            i for i in issues if i.code == "stale_key" and i.key.lower() == "unknown typo"
        )
        self.assertIn("removed from the skill schema", removed_issue.message)
        self.assertIn("not declared in the skill schema", unknown_issue.message)

    def test_baseline_detects_changed_default_even_when_unset(self) -> None:
        baseline = prefs.load_baseline(str(FIXTURES / "baseline-v1.json"))
        issues = prefs.validate_active_skills(
            str(FIXTURES / "active-skills"),
            managed={"guard-skill": {"Approval owner": "sec-team"}},
            baseline=baseline,
        )
        by_code_key = {(issue.code, issue.key.lower()) for issue in issues}
        self.assertIn(("changed_default", "strict level"), by_code_key)
        self.assertIn(("changed_default", "tool call guard"), by_code_key)
        self.assertNotIn(("missing_required", "approval owner"), by_code_key)

    def test_same_user_and_project_dir_does_not_duplicate_issues(self) -> None:
        invalid_dir = str(FIXTURES / "user-invalid")
        issues = prefs.validate_active_skills(
            str(FIXTURES / "active-skills"),
            project_skills_dir=invalid_dir,
            user_skills_dir=invalid_dir,
        )
        stale_keys = [i for i in issues if i.code == "stale_key" and i.key.lower() == "unknown typo"]
        self.assertEqual(len(stale_keys), 1)

    def test_cli_validate_json_and_write_baseline(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            baseline_out = os.path.join(tmp, "baseline.json")
            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = prefs.main(
                    [
                        "validate",
                        "--skills-dir",
                        str(FIXTURES / "active-skills"),
                        "--project-dir",
                        str(FIXTURES / "project"),
                        "--user-skills-dir",
                        str(FIXTURES / "user-skills"),
                        "--write-baseline",
                        baseline_out,
                        "--json",
                    ]
                )
            self.assertEqual(rc, 0)
            payload = json.loads(buf.getvalue())
            self.assertTrue(payload["ok"])
            self.assertEqual(payload["issues"], [])

            written = json.loads(Path(baseline_out).read_text(encoding="utf-8"))
            self.assertEqual(written["guard-skill"]["Tool call guard"], "block")
            self.assertEqual(written["guard-skill"]["Strict level"], "2")
            self.assertIsNone(written["guard-skill"]["Approval owner"])

    def test_cli_validate_returns_1_on_invalid_preferences(self) -> None:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = prefs.main(
                [
                    "validate",
                    "--skills-dir",
                    str(FIXTURES / "active-skills"),
                    "--user-skills-dir",
                    str(FIXTURES / "user-invalid"),
                ]
            )
        self.assertEqual(rc, 1)
        output = buf.getvalue()
        self.assertIn("(missing_required)", output)
        self.assertIn("(stale_key)", output)
        self.assertIn("(changed_default)", output)
        self.assertIn("(invalid_value)", output)

    def test_cli_resolve_mode_aliases_deny_to_block(self) -> None:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = prefs.main(
                [
                    "resolve",
                    "--skill",
                    "guard-skill",
                    "--key",
                    "Tool call guard",
                    "--project-dir",
                    str(FIXTURES / "project"),
                    "--user-skills-dir",
                    str(FIXTURES / "user-skills"),
                    "--skill-dir",
                    str(FIXTURES / "active-skills" / "guard-skill"),
                    "--mode",
                ]
            )
        self.assertEqual(rc, 0)
        self.assertEqual(buf.getvalue().strip(), "block")


if __name__ == "__main__":
    unittest.main()
