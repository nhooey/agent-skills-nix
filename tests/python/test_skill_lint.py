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

    def test_router_without_core_invariants_fails(self) -> None:
        doc = lint.SkillDocument(
            name="pure-router",
            skill_md=(
                "---\nname: pure-router\ndescription: Load when testing routing.\n---\n\n"
                "# Pure router\n\n"
                "## Topic references\n\n"
                "| Topic | Ref |\n| --- | --- |\n| Alpha | [alpha](references/alpha.md) |\n"
            ),
        )
        problems = lint.lint_skills((doc,), lint.LintSettings())
        self.assertEqual(
            [p.format_line() for p in problems],
            [
                "pure-router: router SKILL.md links to `references/` without an inline "
                "`## Core invariants` section (router-core-invariants)"
            ],
        )

    def test_router_with_empty_core_invariants_fails(self) -> None:
        doc = lint.SkillDocument(
            name="empty-invariants",
            skill_md=(
                "---\nname: empty-invariants\ndescription: Load when testing routing.\n---\n\n"
                "# Empty invariants\n\n"
                "## Core invariants\n\n"
                "See the references below.\n\n"
                "## Topics\n\n"
                "Read [alpha](references/alpha.md).\n"
            ),
        )
        problems = lint.lint_skills((doc,), lint.LintSettings())
        self.assertEqual(
            [p.format_line() for p in problems],
            [
                "empty-invariants: router SKILL.md `## Core invariants` section "
                "contains no bullet rules (router-core-invariants)"
            ],
        )

    def test_router_with_recognized_core_headings_passes(self) -> None:
        headings = (
            "## Core invariants",
            "## Core local invariants",
            "## Core rules",
            "## Core non-obvious policies",
            "## Non-obvious macOS gotchas",
        )
        for heading in headings:
            doc = lint.SkillDocument(
                name="good-router",
                skill_md=(
                    "---\nname: good-router\ndescription: Load when testing routing.\n---\n\n"
                    "# Good router\n\n"
                    f"{heading}\n\n"
                    "- Keep one non-obvious rule inline.\n\n"
                    "## Topics\n\n"
                    "Read [alpha](references/alpha.md).\n"
                ),
            )
            self.assertEqual(lint.lint_skills((doc,), lint.LintSettings()), (), heading)

    def test_non_router_and_code_block_references_pass(self) -> None:
        non_router = lint.SkillDocument(
            name="leaf-skill",
            skill_md=(
                "---\nname: leaf-skill\ndescription: Load when testing leaf.\n---\n\n"
                "# Leaf skill\n\nPlain body without references.\n"
            ),
        )
        code_only = lint.SkillDocument(
            name="code-only",
            skill_md=(
                "---\nname: code-only\ndescription: Load when testing fences.\n---\n\n"
                "# Code only\n\n"
                "```markdown\n[alpha](references/alpha.md)\n```\n"
            ),
        )
        self.assertEqual(
            lint.lint_skills((non_router, code_only), lint.LintSettings()), ()
        )

    def test_router_core_invariants_toggle_disables_check(self) -> None:
        doc = lint.SkillDocument(
            name="pure-router",
            skill_md=(
                "---\nname: pure-router\ndescription: Load when testing routing.\n---\n\n"
                "# Pure router\n\nRead [alpha](references/alpha.md).\n"
            ),
        )
        problems = lint.lint_skills(
            (doc,), lint.LintSettings(router_core_invariants=False)
        )
        self.assertEqual(problems, ())


if __name__ == "__main__":
    unittest.main()
