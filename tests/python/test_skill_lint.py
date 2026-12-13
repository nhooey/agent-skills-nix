"""Fixture and unit tests for unified ``skill-lint`` rules."""

from __future__ import annotations

import io
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "lib" / "python"))

import skill_lint as lint  # noqa: E402

FIXTURES = ROOT / "tests" / "fixtures" / "skill-lint"


class TestSkillLintFixtures(unittest.TestCase):
    def test_passing_fixture_passes(self) -> None:
        skills_dir = str(FIXTURES / "passing" / "skills")
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = lint.main([skills_dir])
        self.assertEqual(rc, 0)
        self.assertIn("passes", buf.getvalue())

    def test_related_skills_missing_section_fails(self) -> None:
        docs = lint.load_skills(
            str(FIXTURES / "failing-related-missing-section" / "skills")
        )
        problems = lint.lint_skills(docs, lint.LintSettings())
        lines = [p.format_line() for p in problems]
        self.assertEqual(
            lines,
            [
                "mentions-without-section: SKILL.md mentions umbrella skill "
                "`umbrella-workflows` without a `## Related skills` section (related-skills)"
            ],
        )

    def test_related_skills_omitted_entry_fails(self) -> None:
        docs = lint.load_skills(str(FIXTURES / "failing-related-omitted" / "skills"))
        problems = lint.lint_skills(docs, lint.LintSettings())
        lines = [p.format_line() for p in problems]
        self.assertEqual(
            lines,
            [
                "mentions-omitted: SKILL.md mentions umbrella skill "
                "`umbrella-workflows` without listing it in `## Related skills` (related-skills)"
            ],
        )

    def test_configured_umbrella_skills_catches_external_umbrella(self) -> None:
        doc = lint.SkillDocument(
            name="leaf-skill",
            skill_md="---\nname: leaf-skill\ndescription: Load when testing.\n---\n\nSee `design-hygiene`.\n",
        )
        problems = lint.lint_skills(
            (doc,),
            lint.LintSettings(umbrella_skills=("design-hygiene",)),
        )
        self.assertEqual(len(problems), 1)
        self.assertEqual(problems[0].rule, "related-skills")
        self.assertIn("design-hygiene", problems[0].message)

    def test_code_block_mentions_do_not_trigger_related_skills(self) -> None:
        doc = lint.SkillDocument(
            name="leaf-skill",
            skill_md=(
                "---\nname: leaf-skill\ndescription: Load when testing.\n---\n\n"
                "```markdown\nMentioning umbrella-workflows in code only.\n```\n"
            ),
        )
        problems = lint.lint_skills(
            (doc,),
            lint.LintSettings(umbrella_skills=("umbrella-workflows",)),
        )
        self.assertEqual(problems, ())

    def test_preferences_section_failures(self) -> None:
        docs = lint.load_skills(str(FIXTURES / "failing-prefs-section" / "skills"))
        problems = lint.lint_skills(docs, lint.LintSettings())
        by_skill = {}
        for p in problems:
            by_skill.setdefault(p.skill, []).append((p.rule, p.message))

        self.assertTrue(
            any(
                rule == "preferences-section" and "preferences.defaults.md" in msg
                for rule, msg in by_skill.get("missing-defaults", [])
            )
        )
        self.assertTrue(
            any(
                rule == "preferences-section" and "## Your preferences" in msg
                for rule, msg in by_skill.get("missing-section", [])
            )
        )
        self.assertTrue(
            any(
                rule == "preferences-section" and "other-skill.preferences.md" in msg
                for rule, msg in by_skill.get("wrong-filename", [])
            )
        )
        self.assertTrue(
            any(
                rule == "preferences-section" and "standard preferences-section template" in msg
                for rule, msg in by_skill.get("bad-bang-command", [])
            )
        )

    def test_preferences_schema_failures_and_unknown_keys(self) -> None:
        docs = lint.load_skills(str(FIXTURES / "failing-prefs-schema" / "skills"))
        problems = lint.lint_skills(docs, lint.LintSettings())
        lines = [p.format_line() for p in problems]

        self.assertTrue(
            any(
                "empty-schema: preferences.defaults.md declares no preference keys (preferences-schema)"
                == line
                for line in lines
            )
        )
        self.assertTrue(
            any(
                "duplicate-and-bad-type:" in line and "duplicate key" in line
                for line in lines
            )
        )
        self.assertTrue(
            any(
                "duplicate-and-bad-type:" in line and "not in allowed values" in line
                for line in lines
            )
        )
        self.assertTrue(
            any(
                "duplicate-and-bad-type:" in line and "does not match type `int`" in line
                for line in lines
            )
        )
        self.assertTrue(
            any(
                "duplicate-and-bad-type:" in line and "unknown type `bogus`" in line
                for line in lines
            )
        )
        self.assertTrue(
            any(
                "unknown-inline-key:" in line and "Undocumented key" in line
                for line in lines
            )
        )
        self.assertTrue(
            any(
                "unknown-inline-key:" in line and "Mystery option" in line
                for line in lines
            )
        )

    def test_rule_toggles_disable_checks(self) -> None:
        docs = lint.load_skills(str(FIXTURES / "failing-related-omitted" / "skills"))
        problems = lint.lint_skills(docs, lint.LintSettings(related_skills=False))
        self.assertEqual(problems, ())


if __name__ == "__main__":
    unittest.main()
