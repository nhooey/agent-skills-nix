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

    def test_failing_anti_bloat_fixtures_report_expected_rules(self) -> None:
        docs = lint.load_skills(str(FIXTURES / "failing-anti-bloat" / "skills"))
        problems = lint.lint_skills(docs, lint.LintSettings())
        by_skill: dict[str, list[tuple[str, str]]] = {}
        for problem in problems:
            by_skill.setdefault(problem.skill, []).append(
                (problem.rule, problem.message)
            )

        self.assertTrue(
            any(
                rule == "cross-layer-duplication"
                and "duplicate 2 prose sentence(s)" in msg
                for rule, msg in by_skill.get("dup-sentences", [])
            )
        )
        self.assertTrue(
            any(
                rule == "cross-layer-duplication" and "5-gram overlap" in msg
                for rule, msg in by_skill.get("dup-overlap", [])
            )
        )
        self.assertTrue(
            any(
                rule == "harness-specificity"
                and "harness/antigravity.md" in msg
                and "lacks any `antigravity`-specific identifier" in msg
                for rule, msg in by_skill.get("generic-antigravity-harness", [])
            )
        )
        self.assertTrue(
            any(
                rule == "harness-specificity"
                and "harness/claude-code.md" in msg
                and "lacks any `claude-code`-specific identifier" in msg
                for rule, msg in by_skill.get("generic-claude-harness", [])
            )
        )
        self.assertTrue(
            any(
                rule == "harness-specificity"
                and "harness/antigravity.md" in msg
                and "duplicates 2 prose sentence(s)" in msg
                for rule, msg in by_skill.get("dup-harness-prose", [])
            )
        )

    def test_cross_layer_duplication_ignores_code_headings_tables_and_routing(
        self,
    ) -> None:
        shared_code = (
            "```bash\n"
            "# Repeat exact commands across code examples safely.\n"
            "verify-release --strict --archive dist/release.tar.gz --manifest checksums.json\n"
            "```\n"
        )
        shared_table = (
            "| Topic | Reference |\n"
            "| --- | --- |\n"
            "| Release verification | [guide.md](references/guide.md) |\n"
        )
        doc = lint.SkillDocument(
            name="clean-layers",
            skill_md=(
                "---\n"
                "name: clean-layers\n"
                "description: Load when verifying ignored constructs in duplication checks.\n"
                "---\n\n"
                "# Shared heading title\n\n"
                "## Core invariants\n\n"
                "- Keep top-level routing concise and link deeper walkthroughs cleanly.\n\n"
                f"{shared_table}\n"
                "- [guide.md](references/guide.md): detailed walkthrough for release validation.\n\n"
                f"{shared_code}\n"
                "## Your preferences\n\n"
                "Read `clean-layers.preferences.md` beside this skill folder, then "
                "`.agents/skills/clean-layers.preferences.md` in the project.\n"
                "A project's file overrides the user's, and the user's overrides this skill's defaults.\n"
            ),
            defaults_md="- Guard mode: remind [type: enum(remind, block)]\n",
            reference_files=(
                (
                    "references/guide.md",
                    (
                        "# Shared heading title\n\n"
                        f"{shared_table}\n"
                        "- [guide.md](references/guide.md): detailed walkthrough for release validation.\n\n"
                        f"{shared_code}\n"
                        "Inspect every signature envelope against the pinned key before publishing.\n"
                    ),
                ),
            ),
            harness_files=(
                (
                    "harness/claude-code.md",
                    (
                        "# Claude Code harness\n\n"
                        "## Your preferences\n\n"
                        '!`cat "$(dirname "${CLAUDE_SKILL_DIR}")/clean-layers.preferences.md" '
                        '"${CLAUDE_PROJECT_DIR}/.agents/skills/clean-layers.preferences.md" '
                        "2>/dev/null || true`\n\n"
                        "A project's file overrides the user's, and the user's overrides this skill's defaults.\n"
                    ),
                ),
            ),
        )
        self.assertEqual(lint.lint_skills((doc,), lint.LintSettings()), ())

    def test_harness_specificity_catches_wrong_vendor_and_paraphrased_base_prose(
        self,
    ) -> None:
        base_skill = (
            "---\nname: mixed-bloat\ndescription: Load when testing harness checks.\n---\n\n"
            "# Mixed bloat\n\n"
            "Before promoting a release archive across clusters, run deterministic signature "
            "verification in an isolated directory and archive immutable checksum manifests "
            "alongside operator notes for independent auditing.\n"
        )
        wrong_vendor = (
            "# Antigravity notes\n\n"
            "## Wrong vendor tooling\n\n"
            "Invoke `AskUserQuestion` with four options and configure `PreToolUse` hooks "
            "inside `${CLAUDE_PROJECT_DIR}` whenever launching interactive workflows for "
            "pull request reviews across repositories.\n"
            "Verify every interactive prompt splits large option sets cleanly before asking.\n"
        )
        paraphrased_base = (
            "# Codex CLI notes\n\n"
            "## Codex release checks\n\n"
            "Run `codex exec` for verification.\n"
            "When promoting a release archive across clusters, always run deterministic signature "
            "verification in an isolated directory and archive immutable checksum manifests "
            "alongside operator notes for independent auditing.\n"
        )
        doc = lint.SkillDocument(
            name="mixed-bloat",
            skill_md=base_skill,
            harness_files=(
                ("harness/antigravity.md", wrong_vendor),
                ("harness/codex.md", paraphrased_base),
            ),
        )
        problems = lint.lint_skills(
            (doc,),
            lint.LintSettings(cross_layer_duplication=False, harness_specificity=True),
        )
        messages = [p.format_line() for p in problems]
        self.assertTrue(
            any(
                "harness/antigravity.md" in line
                and "lacks any `antigravity`-specific identifier" in line
                for line in messages
            ),
            messages,
        )
        self.assertTrue(
            any(
                "harness/codex.md" in line and "overlaps" in line
                for line in messages
            ),
            messages,
        )

    def test_harness_specificity_catches_generic_codex_and_opencode_sections(
        self,
    ) -> None:
        generic_body = (
            "## General architecture advice\n\n"
            "Keep domain logic pure, immutable, and free from hidden side effects across "
            "every service module while pushing filesystem and network access to thin outer "
            "shell entrypoints.\n"
        )
        doc = lint.SkillDocument(
            name="generic-peers",
            skill_md="---\nname: generic-peers\ndescription: Load when testing harnesses.\n---\n\n# Peers\n",
            harness_files=(
                ("harness/codex.md", f"# Codex CLI notes\n\n{generic_body}"),
                ("harness/opencode.md", f"# OpenCode notes\n\n{generic_body}"),
            ),
        )
        problems = lint.lint_skills((doc,), lint.LintSettings())
        lines = [p.format_line() for p in problems]
        self.assertEqual(len(lines), 2, lines)
        self.assertTrue(any("`codex`-specific identifier" in l for l in lines))
        self.assertTrue(any("`opencode`-specific identifier" in l for l in lines))

    def test_anti_bloat_and_harness_specificity_opt_outs(self) -> None:
        docs = lint.load_skills(str(FIXTURES / "failing-anti-bloat" / "skills"))
        disabled = lint.LintSettings(
            cross_layer_duplication=False,
            harness_specificity=False,
        )
        self.assertEqual(lint.lint_skills(docs, disabled), ())

        parsed = lint.settings_from_dict(
            {
                "skills-dir": "skills",
                "lint": {
                    "cross-layer-duplication": False,
                    "duplicate-sentence-min-words": 12,
                    "min-duplicate-sentences": 0,
                    "max-cross-layer-overlap-percent": 0,
                    "overlap-ngram-size": 6,
                    "min-shared-ngrams": 10,
                    "harness-specificity": False,
                    "harness-min-section-words": 0,
                    "harness-max-base-overlap-percent": 0,
                },
            }
        )
        self.assertFalse(parsed.cross_layer_duplication)
        self.assertEqual(parsed.duplicate_sentence_min_words, 12)
        self.assertEqual(parsed.min_duplicate_sentences, 0)
        self.assertEqual(parsed.max_cross_layer_overlap_percent, 0)
        self.assertEqual(parsed.overlap_ngram_size, 6)
        self.assertEqual(parsed.min_shared_ngrams, 10)
        self.assertFalse(parsed.harness_specificity)
        self.assertEqual(parsed.harness_min_section_words, 0)
        self.assertEqual(parsed.harness_max_base_overlap_percent, 0)


if __name__ == "__main__":
    unittest.main()
