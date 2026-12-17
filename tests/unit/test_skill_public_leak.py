"""Pure core and CLI unit tests for ``skill_public_leak``."""

from __future__ import annotations

import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "lib" / "python"))

import skill_public_leak as leak  # noqa: E402


class TestSkillPublicLeak(unittest.TestCase):
    def test_detects_host_home_paths_and_ignores_portable_placeholders(self) -> None:
        text = "\n".join(
            (
                "Portable ~/code/project and $HOME/work are safe.",
                "Placeholder /Users/<name>/docs and /home/$USER/code are safe.",
                "Shared /Users/Shared/bin is allowed by default.",
                "Leak macOS: /Users/alice/code/app",
                "Leak Linux: /home/bob/work/notes",
                r"Leak Windows: C:\Users\carol\repo",
            )
        )
        findings = leak.scan_text("demo/SKILL.md", text, leak.LeakConfig())
        self.assertEqual(len(findings), 3)
        self.assertEqual([f.line for f in findings], [4, 5, 6])
        self.assertTrue(all(f.rule == "home-path" for f in findings))
        self.assertEqual(
            [f.match for f in findings],
            ["/Users/alice", "/home/bob", r"C:\Users\carol"],
        )

    def test_detects_configured_forbidden_terms_case_insensitively_on_boundaries(
        self,
    ) -> None:
        text = "\n".join(
            (
                "Safe: super-example-private-repo-extended should not match.",
                "Leak: see github.com/acme/example-private-repo for notes.",
                "Leak upper: EXAMPLE-PRIVATE-REPO/flake.nix",
            )
        )
        cfg = leak.LeakConfig(
            check_home_paths=False,
            forbidden_terms=("example-private-repo",),
        )
        findings = leak.scan_text("demo/SKILL.md", text, cfg)
        self.assertEqual(len(findings), 2)
        self.assertEqual([f.line for f in findings], [2, 3])
        self.assertTrue(all(f.rule == "forbidden-term" for f in findings))

    def test_allow_patterns_and_strict_home_names(self) -> None:
        text = "Path /Users/Shared/tool and /Users/alice/allowed-doc\n"
        strict = leak.LeakConfig(allowed_home_names=())
        self.assertEqual(len(leak.scan_text("a.md", text, strict)), 2)

        exempt = leak.LeakConfig(allow_patterns=(r"/Users/alice/allowed-doc",))
        self.assertEqual(leak.scan_text("a.md", text, exempt), ())

    def test_cli_scans_directories_skips_binary_and_emits_json(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            skill_dir = root / "share" / "agent-skills" / "demo"
            skill_dir.mkdir(parents=True)
            (skill_dir / "SKILL.md").write_text(
                "---\nname: demo\ndescription: Clean skill.\n---\nUse ~/code.\n",
                encoding="utf-8",
            )
            (skill_dir / "blob.bin").write_bytes(b"\x00/Users/alice/binary")
            (skill_dir / ".agent-skills-nix-managed.json").write_text(
                '{"note": "/Users/alice/ignored"}\n',
                encoding="utf-8",
            )

            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = leak.main(["--json", str(root)])
            self.assertEqual(rc, 0)
            payload = json.loads(buf.getvalue())
            self.assertEqual(payload["status"], "PASS")
            self.assertEqual(payload["scanned_files"], 1)

            (skill_dir / "SKILL.md").write_text(
                "Bad ref: /Users/alice/secret and acme-internal-repo\n",
                encoding="utf-8",
            )
            fail_buf = io.StringIO()
            with redirect_stdout(fail_buf):
                rc_fail = leak.main(
                    ["--forbid", "acme-internal-repo", "--json", str(root)]
                )
            self.assertEqual(rc_fail, 1)
            fail_payload = json.loads(fail_buf.getvalue())
            self.assertEqual(fail_payload["status"], "FAIL")
            self.assertEqual(len(fail_payload["findings"]), 2)


if __name__ == "__main__":
    unittest.main()
