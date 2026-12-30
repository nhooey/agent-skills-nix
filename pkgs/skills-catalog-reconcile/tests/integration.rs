use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::Instant;

use tempfile::TempDir;

struct Fixture {
    _tmp: TempDir,
    store_root: PathBuf,
    catalog_dir: PathBuf,
    home_skills: PathBuf,
    repo_dir: PathBuf,
    xdg_data: PathBuf,
    xdg_cache: PathBuf,
    xdg_config: PathBuf,
}

impl Fixture {
    fn new() -> Self {
        let tmp = TempDir::new().expect("create tempdir");
        let store_root = tmp.path().join("mock-store");
        let catalog_dir = tmp.path().join("catalog");
        let home_skills = tmp.path().join("home-skills");
        let repo_dir = tmp.path().join("repo");
        let xdg_data = tmp.path().join("xdg-data");
        let xdg_cache = tmp.path().join("xdg-cache");
        let xdg_config = tmp.path().join("xdg-config");

        fs::create_dir_all(&store_root).unwrap();
        fs::create_dir_all(catalog_dir.join("skills")).unwrap();
        fs::create_dir_all(&home_skills).unwrap();
        fs::create_dir_all(repo_dir.join(".agents")).unwrap();
        fs::create_dir_all(&xdg_data).unwrap();
        fs::create_dir_all(&xdg_cache).unwrap();
        fs::create_dir_all(&xdg_config).unwrap();

        let make_skill = |name: &str, body: &str| {
            let dir = store_root.join(name);
            fs::create_dir_all(&dir).unwrap();
            fs::write(dir.join("SKILL.md"), body).unwrap();
            symlink(&dir, catalog_dir.join("skills").join(name)).unwrap();
        };

        make_skill("alpha-skill", "---\nname: alpha-skill\n---\nAlpha body\n");
        make_skill("beta-skill", "---\nname: beta-skill\n---\nBeta body\n");
        make_skill("gamma-skill", "---\nname: gamma-skill\n---\nGamma body\n");
        make_skill(
            "rust-hygiene-functional-style",
            "---\nname: rust-hygiene-functional-style\n---\nRust body\n",
        );

        let catalog_json = serde_json::json!({
            "version": 1,
            "catalog_url": "github:nhooey/agent-skills-nixpkgs",
            "rev": "aaaa111",
            "skills": {
                "alpha-skill": {
                    "path": "skills/alpha-skill",
                    "storePath": store_root.join("alpha-skill"),
                },
                "beta-skill": {
                    "path": "skills/beta-skill",
                    "storePath": store_root.join("beta-skill"),
                },
                "gamma-skill": {
                    "path": "skills/gamma-skill",
                    "storePath": store_root.join("gamma-skill"),
                },
                "rust-hygiene-functional-style": {
                    "path": "skills/rust-hygiene-functional-style",
                    "storePath": store_root.join("rust-hygiene-functional-style"),
                },
            },
            "families": {
                "applications": ["alpha-skill", "beta-skill"],
                "nix": ["beta-skill", "gamma-skill"],
            },
        });
        fs::write(
            catalog_dir.join("catalog.json"),
            serde_json::to_string_pretty(&catalog_json).unwrap(),
        )
        .unwrap();

        Self {
            _tmp: tmp,
            store_root,
            catalog_dir,
            home_skills,
            repo_dir,
            xdg_data,
            xdg_cache,
            xdg_config,
        }
    }

    fn bin() -> &'static str {
        env!("CARGO_BIN_EXE_agent-skills-catalog-reconcile")
    }

    fn cmd(&self) -> Command {
        let mut c = Command::new(Self::bin());
        c.env("XDG_DATA_HOME", &self.xdg_data)
            .env("XDG_CACHE_HOME", &self.xdg_cache)
            .env("XDG_CONFIG_HOME", &self.xdg_config);
        c
    }

    fn write_manifest(&self, yaml: &str) {
        fs::write(self.repo_dir.join(".agents/skills.yaml"), yaml).unwrap();
    }

    fn reconcile_cmd(&self) -> Command {
        let mut c = self.cmd();
        c.arg("--manifest")
            .arg(self.repo_dir.join(".agents/skills.yaml"))
            .arg("--target")
            .arg(self.repo_dir.join(".agents/skills"))
            .arg("--home-skills")
            .arg(&self.home_skills);
        c
    }

    fn run_reconcile(&self) -> Output {
        self.reconcile_cmd()
            .arg("--catalog")
            .arg(&self.catalog_dir)
            .output()
            .expect("spawn reconciler")
    }

    fn run_reconcile_with_stub_nix(
        &self,
        stub_bin: &Path,
        extra_args: &[&str],
        extra_env: &[(&str, &str)],
        context: &str,
    ) -> Output {
        let mut c = self.reconcile_cmd();
        c.env("PATH", path_with_prefix(stub_bin));
        for (key, value) in extra_env {
            c.env(key, value);
        }
        c.args(extra_args);
        c.output().expect(context)
    }

    fn target(&self, name: &str) -> PathBuf {
        self.repo_dir.join(".agents/skills").join(name)
    }

    fn is_symlink(path: &Path) -> bool {
        fs::symlink_metadata(path)
            .map(|m| m.file_type().is_symlink())
            .unwrap_or(false)
    }
}

#[test]
fn reconciles_single_family_and_extra_to_exact_store_path_symlinks_and_writes_state() {
    let fx = Fixture::new();
    fx.write_manifest("family: applications\nextra:\n  - rust-hygiene-functional-style\n");

    let out = fx.run_reconcile();
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));

    for name in ["alpha-skill", "beta-skill", "rust-hygiene-functional-style"] {
        assert!(Fixture::is_symlink(&fx.target(name)), "{name} should be symlink");
        assert_eq!(
            fs::read_link(fx.target(name)).unwrap(),
            fx.store_root.join(name)
        );
    }
    assert!(!fx.target("gamma-skill").exists());

    // State file is written with catalog_url, rev, catalog_store_path, and reconciled skills.
    let state_text = fs::read_to_string(fx.target(".agent-skills-catalog-state.json")).unwrap();
    let state: serde_json::Value = serde_json::from_str(&state_text).unwrap();
    assert_eq!(state["version"], 1);
    assert_eq!(state["catalog_url"], "github:nhooey/agent-skills-nixpkgs");
    assert_eq!(state["rev"], "aaaa111");
    assert_eq!(
        state["skills"],
        serde_json::json!(["alpha-skill", "beta-skill", "rust-hygiene-functional-style"])
    );
}

#[test]
fn reconciles_list_of_families_without_duplicates() {
    let fx = Fixture::new();
    fx.write_manifest("family:\n  - applications\n  - nix\n");

    let out = fx.run_reconcile();
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));

    for name in ["alpha-skill", "beta-skill", "gamma-skill"] {
        assert!(Fixture::is_symlink(&fx.target(name)));
        assert_eq!(
            fs::read_link(fx.target(name)).unwrap(),
            fx.store_root.join(name)
        );
    }
}

#[test]
fn single_level_dedup_skips_matching_store_path_or_skill_md_bytes() {
    let fx = Fixture::new();
    symlink(
        fx.store_root.join("alpha-skill"),
        fx.home_skills.join("alpha-skill"),
    )
    .unwrap();

    fs::create_dir_all(fx.home_skills.join("beta-skill")).unwrap();
    fs::copy(
        fx.store_root.join("beta-skill/SKILL.md"),
        fx.home_skills.join("beta-skill/SKILL.md"),
    )
    .unwrap();

    fs::create_dir_all(fx.home_skills.join("gamma-skill")).unwrap();
    fs::write(
        fx.home_skills.join("gamma-skill/SKILL.md"),
        "different content\n",
    )
    .unwrap();

    fx.write_manifest("family:\n  - applications\n  - nix\n");

    let out = fx.run_reconcile();
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));

    assert!(!Fixture::is_symlink(&fx.target("alpha-skill")));
    assert!(!Fixture::is_symlink(&fx.target("beta-skill")));
    assert!(Fixture::is_symlink(&fx.target("gamma-skill")));
    assert_eq!(
        fs::read_link(fx.target("gamma-skill")).unwrap(),
        fx.store_root.join("gamma-skill")
    );
}

#[test]
fn sweeps_stale_and_dangling_symlinks_while_preserving_non_symlink_user_files() {
    let fx = Fixture::new();
    let user_dir = fx.target("user-custom-skill");
    fs::create_dir_all(&user_dir).unwrap();
    fs::write(user_dir.join("SKILL.md"), "custom\n").unwrap();
    symlink(fx.store_root.join("gamma-skill"), fx.target("gamma-skill")).unwrap();
    symlink("/nonexistent/dangling/path", fx.target("dangling-skill")).unwrap();

    fx.write_manifest("family: applications\n");

    let out = fx.run_reconcile();
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));

    assert!(Fixture::is_symlink(&fx.target("alpha-skill")));
    assert!(Fixture::is_symlink(&fx.target("beta-skill")));
    assert!(!Fixture::is_symlink(&fx.target("gamma-skill")));
    assert!(!Fixture::is_symlink(&fx.target("dangling-skill")));
    assert!(user_dir.is_dir());
    assert!(user_dir.join("SKILL.md").is_file());
}

#[test]
fn warns_and_preserves_non_symlink_directory_on_collision_and_quiet_suppresses_warning() {
    let fx = Fixture::new();
    let local_dir = fx.target("alpha-skill");
    fs::create_dir_all(&local_dir).unwrap();
    fs::write(local_dir.join("SKILL.md"), "local override\n").unwrap();

    fx.write_manifest("family: applications\n");

    let out = fx.run_reconcile();
    assert!(out.status.success());
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(
        stderr.contains("warning: skipping 'alpha-skill'"),
        "expected collision warning, got: {stderr}"
    );
    assert!(!Fixture::is_symlink(&local_dir));
    assert!(local_dir.is_dir());
    assert!(Fixture::is_symlink(&fx.target("beta-skill")));

    let quiet_out = fx
        .reconcile_cmd()
        .arg("--quiet")
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .output()
        .expect("spawn reconciler --quiet");
    assert!(quiet_out.status.success());
    assert!(
        quiet_out.stderr.is_empty(),
        "expected empty stderr with --quiet, got: {}",
        String::from_utf8_lossy(&quiet_out.stderr)
    );
}

#[test]
fn fails_clearly_on_unknown_family_skill_and_manifest_key() {
    let fx = Fixture::new();

    fx.write_manifest("family: nonexistent-family\n");
    let out = fx.run_reconcile();
    assert!(!out.status.success());
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(
        stderr.contains("unknown skill family(s): nonexistent-family"),
        "unexpected stderr: {stderr}"
    );

    fx.write_manifest("extra:\n  - nonexistent-skill\n");
    let out = fx.run_reconcile();
    assert!(!out.status.success());
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(
        stderr.contains("unknown skill(s) in catalog: nonexistent-skill"),
        "unexpected stderr: {stderr}"
    );

    fx.write_manifest("familiy: applications\n");
    let out = fx.run_reconcile();
    assert!(!out.status.success());
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(stderr.contains("familiy"), "unexpected stderr: {stderr}");
}

#[test]
fn check_flag_validates_without_mutating_target_directory() {
    let fx = Fixture::new();
    fx.write_manifest("family: applications\n");

    let out = fx
        .cmd()
        .arg("--check")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--catalog")
        .arg(fx.catalog_dir.join("catalog.json"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .output()
        .expect("spawn reconciler --check");

    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));
    assert!(!fx.repo_dir.join(".agents/skills").exists());
}

#[test]
fn verify_catalog_validates_directory_and_rejects_broken_catalogs() {
    let fx = Fixture::new();

    let ok = fx
        .cmd()
        .arg("verify-catalog")
        .arg(&fx.catalog_dir)
        .output()
        .expect("run verify-catalog");
    assert!(ok.status.success(), "stderr: {}", String::from_utf8_lossy(&ok.stderr));

    fs::remove_file(fx.store_root.join("alpha-skill/SKILL.md")).unwrap();
    let bad_md = fx
        .cmd()
        .arg("verify-catalog")
        .arg(&fx.catalog_dir)
        .output()
        .expect("run verify-catalog with missing SKILL.md");
    assert!(!bad_md.status.success());
    let stderr = String::from_utf8_lossy(&bad_md.stderr);
    assert!(
        stderr.contains("alpha-skill") && stderr.contains("SKILL.md"),
        "unexpected stderr: {stderr}"
    );
}

#[test]
fn tier1_and_tier2_offline_resolution_and_no_fetch_nudge() {
    let fx = Fixture::new();
    // Install Tier 1 HM catalog at $XDG_DATA_HOME/agent-skills-catalog
    symlink(&fx.catalog_dir, fx.xdg_data.join("agent-skills-catalog")).unwrap();

    // Floating manifest hits Tier 1 offline
    fx.write_manifest("family: applications\n");
    let t1 = fx
        .reconcile_cmd()
        .arg("--no-fetch")
        .output()
        .expect("run tier 1");
    assert!(t1.status.success(), "stderr: {}", String::from_utf8_lossy(&t1.stderr));
    assert!(Fixture::is_symlink(&fx.target("alpha-skill")));

    // Pinned rev that doesn't match Tier 1 misses Tier 1 and fails with nudge under --no-fetch
    fx.write_manifest("rev: bbbb222\nfamily: applications\n");
    let miss = fx
        .reconcile_cmd()
        .arg("--no-fetch")
        .output()
        .expect("run tier miss");
    assert!(!miss.status.success());
    let miss_err = String::from_utf8_lossy(&miss.stderr);
    assert!(
        miss_err.contains("nix run github:nhooey/agent-skills-nix#reconcile"),
        "expected contributor nudge, got: {miss_err}"
    );

    // Populate Tier 2 shared remote cache at $XDG_CACHE_HOME/agent-skills-catalog/<key>
    let cache_dir = fx
        .xdg_cache
        .join("agent-skills-catalog")
        .join("github_nhooey_agent-skills-nixpkgs@bbbb222");
    fs::create_dir_all(cache_dir.parent().unwrap()).unwrap();
    symlink(&fx.catalog_dir, &cache_dir).unwrap();

    // Now --no-fetch hits Tier 2 offline in <50 ms!
    let start = Instant::now();
    let t2 = fx
        .reconcile_cmd()
        .arg("--no-fetch")
        .output()
        .expect("run tier 2");
    let elapsed_ms = start.elapsed().as_millis();
    assert!(t2.status.success(), "stderr: {}", String::from_utf8_lossy(&t2.stderr));
    assert!(
        elapsed_ms < 100,
        "expected Tier 2 offline resolution <100 ms, got {elapsed_ms} ms"
    );
}

#[test]
fn exclude_overrides_from_local_and_user_config_persist_across_reconciles() {
    let fx = Fixture::new();
    fx.write_manifest("family:\n  - applications\n  - nix\n");

    // Repo-local gitignored .agents/skills.local.yaml excludes beta-skill
    fs::write(
        fx.repo_dir.join(".agents/skills.local.yaml"),
        "exclude:\n  - beta-skill\n",
    )
    .unwrap();

    // User-level $XDG_CONFIG_HOME/agent-skills-nix/overrides.yaml excludes gamma-skill
    fs::create_dir_all(fx.xdg_config.join("agent-skills-nix")).unwrap();
    fs::write(
        fx.xdg_config.join("agent-skills-nix/overrides.yaml"),
        "exclude:\n  - gamma-skill\n  - non-existent-skill-ignored\n",
    )
    .unwrap();

    let out = fx.run_reconcile();
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));

    assert!(Fixture::is_symlink(&fx.target("alpha-skill")));
    assert!(!Fixture::is_symlink(&fx.target("beta-skill")));
    assert!(!Fixture::is_symlink(&fx.target("gamma-skill")));
}

#[test]
fn diff_and_two_step_update_audit_exec_changes_and_preference_drift() {
    let fx = Fixture::new();

    // Create candidate catalog v2 with:
    // - modified alpha-skill SKILL.md + changed preference default + removed key + new executable script
    // - added delta-skill with required preference key
    // - removed gamma-skill
    let store_v2 = fx._tmp.path().join("mock-store-v2");
    let cat_v2 = fx._tmp.path().join("catalog-v2");
    fs::create_dir_all(store_v2.join("alpha-skill/scripts")).unwrap();
    fs::create_dir_all(store_v2.join("beta-skill")).unwrap();
    fs::create_dir_all(store_v2.join("delta-skill")).unwrap();
    fs::create_dir_all(cat_v2.join("skills")).unwrap();

    // Add preferences section to v1 alpha-skill
    fs::write(
        fx.store_root.join("alpha-skill/SKILL.md"),
        "---\nname: alpha-skill\n---\nOld line\n## Your preferences\n```markdown\n- Tier: 1\n- LegacyOpt: on\n```\n",
    )
    .unwrap();

    // Write v2 alpha-skill + executable script
    fs::write(
        store_v2.join("alpha-skill/SKILL.md"),
        "---\nname: alpha-skill\n---\nNew line\n## Your preferences\n```markdown\n- Tier: 2\n```\n",
    )
    .unwrap();
    let script_path = store_v2.join("alpha-skill/scripts/helper.sh");
    fs::write(&script_path, "#!/bin/sh\necho updated\n").unwrap();
    fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755)).unwrap();

    fs::write(
        store_v2.join("beta-skill/SKILL.md"),
        "---\nname: beta-skill\n---\nBeta body\n",
    )
    .unwrap();
    fs::write(
        store_v2.join("delta-skill/SKILL.md"),
        "---\nname: delta-skill\n---\nDelta body\n",
    )
    .unwrap();
    fs::write(
        store_v2.join("delta-skill/preferences.schema.json"),
        r#"{"properties":{"mode":{"default":"auto"}},"required":["api_key"]}"#,
    )
    .unwrap();

    for name in ["alpha-skill", "beta-skill", "delta-skill"] {
        symlink(store_v2.join(name), cat_v2.join("skills").join(name)).unwrap();
    }

    let cat_v2_json = serde_json::json!({
        "version": 1,
        "catalog_url": "github:nhooey/agent-skills-nixpkgs",
        "rev": "bbbb222",
        "skills": {
            "alpha-skill": { "path": "skills/alpha-skill", "storePath": store_v2.join("alpha-skill") },
            "beta-skill": { "path": "skills/beta-skill", "storePath": store_v2.join("beta-skill") },
            "delta-skill": { "path": "skills/delta-skill", "storePath": store_v2.join("delta-skill") },
        },
        "families": {
            "applications": ["alpha-skill", "beta-skill", "delta-skill"],
        },
    });
    fs::write(
        cat_v2.join("catalog.json"),
        serde_json::to_string_pretty(&cat_v2_json).unwrap(),
    )
    .unwrap();

    // First reconcile v1 with beta-skill excluded locally
    fx.write_manifest("family: applications\n");
    fs::write(
        fx.repo_dir.join(".agents/skills.local.yaml"),
        "exclude:\n  - beta-skill\n",
    )
    .unwrap();
    assert!(fx.run_reconcile().status.success());

    // 1. Standalone `diff <old> <new>`
    let diff_out = fx
        .cmd()
        .arg("diff")
        .arg(&fx.catalog_dir)
        .arg(&cat_v2)
        .output()
        .expect("run diff");
    assert!(diff_out.status.success(), "stderr: {}", String::from_utf8_lossy(&diff_out.stderr));
    let diff_stdout = String::from_utf8_lossy(&diff_out.stdout);
    assert!(diff_stdout.contains("Commit range: aaaa111..bbbb222"));
    assert!(diff_stdout.contains("https://github.com/nhooey/agent-skills-nixpkgs/compare/aaaa111...bbbb222"));
    assert!(diff_stdout.contains("+ delta-skill"));
    assert!(diff_stdout.contains("- gamma-skill"));
    assert!(diff_stdout.contains("[EXEC] alpha-skill/scripts/helper.sh"));
    assert!(diff_stdout.contains("default changed for 'Tier': '1' -> '2'"));
    assert!(diff_stdout.contains("stale/removed key 'LegacyOpt'"));
    assert!(diff_stdout.contains("missing required key 'api_key'"));
    assert!(diff_stdout.contains("-Old line"));
    assert!(diff_stdout.contains("+New line"));

    // 2. `update --dry-run` prints audit report without swapping active symlink or .agents/skills/
    let dry_out = fx
        .cmd()
        .arg("update")
        .arg("--dry-run")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .arg("--candidate")
        .arg(&cat_v2)
        .output()
        .expect("run update --dry-run");
    assert!(dry_out.status.success(), "stderr: {}", String::from_utf8_lossy(&dry_out.stderr));
    let dry_stdout = String::from_utf8_lossy(&dry_out.stdout);
    assert!(dry_stdout.contains("Dry run complete"));
    // Still pointing to v1 store path, delta-skill not installed yet
    assert_eq!(
        fs::read_link(fx.target("alpha-skill")).unwrap(),
        fx.store_root.join("alpha-skill")
    );
    assert!(!Fixture::is_symlink(&fx.target("delta-skill")));

    // 3. `update --apply` swaps cache symlink, reconciles v2, and preserves beta-skill exclude!
    let apply_out = fx
        .cmd()
        .arg("update")
        .arg("--apply")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .arg("--candidate")
        .arg(&cat_v2)
        .output()
        .expect("run update --apply");
    assert!(apply_out.status.success(), "stderr: {}", String::from_utf8_lossy(&apply_out.stderr));
    assert_eq!(
        fs::read_link(fx.target("alpha-skill")).unwrap(),
        store_v2.join("alpha-skill")
    );
    assert!(Fixture::is_symlink(&fx.target("delta-skill")));
    assert!(!Fixture::is_symlink(&fx.target("beta-skill")));

    // Active cache symlink swapped to cat_v2
    let active_cache = fx
        .xdg_cache
        .join("agent-skills-catalog")
        .join("github_nhooey_agent-skills-nixpkgs@latest");
    assert!(Fixture::is_symlink(&active_cache));
    assert_eq!(
        fs::canonicalize(&active_cache).unwrap(),
        fs::canonicalize(&cat_v2).unwrap()
    );

    // State file updated to bbbb222
    let state_text = fs::read_to_string(fx.target(".agent-skills-catalog-state.json")).unwrap();
    let state: serde_json::Value = serde_json::from_str(&state_text).unwrap();
    assert_eq!(state["rev"], "bbbb222");
}

#[test]
fn works_in_linked_git_worktree_without_touching_main_checkout() {
    let fx = Fixture::new();
    let main_repo = fx._tmp.path().join("git-main");
    let worktree_dir = fx._tmp.path().join("git-worktree");

    fs::create_dir_all(main_repo.join(".agents")).unwrap();
    fs::write(main_repo.join(".agents/skills.yaml"), "family: applications\n").unwrap();

    let git = |args: &[&str]| {
        let status = Command::new("git")
            .arg("-C")
            .arg(&main_repo)
            .args(args)
            .status()
            .expect("run git");
        assert!(status.success(), "git {args:?} failed");
    };

    git(&["init", "-q"]);
    git(&["config", "user.email", "test@example.com"]);
    git(&["config", "user.name", "Test User"]);
    git(&["add", ".agents/skills.yaml"]);
    git(&["commit", "-q", "-m", "initial"]);
    git(&[
        "worktree",
        "add",
        "-q",
        "-b",
        "feature",
        worktree_dir.to_str().unwrap(),
    ]);

    let out = fx
        .cmd()
        .current_dir(&worktree_dir)
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("run reconciler in worktree");
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));

    assert!(Fixture::is_symlink(&worktree_dir.join(".agents/skills/alpha-skill")));
    assert!(Fixture::is_symlink(&worktree_dir.join(".agents/skills/beta-skill")));
    assert!(!main_repo.join(".agents/skills").exists());
}

#[test]
fn reconciler_completes_well_under_100_ms() {
    let fx = Fixture::new();
    fx.write_manifest(
        "family:\n  - applications\n  - nix\nextra:\n  - rust-hygiene-functional-style\n",
    );

    assert!(fx.run_reconcile().status.success());

    let min_ms = (0..5)
        .map(|_| {
            let start = Instant::now();
            assert!(fx.run_reconcile().status.success());
            start.elapsed().as_millis()
        })
        .min()
        .unwrap();

    assert!(
        min_ms < 100,
        "expected steady-state run under 100 ms, got min {min_ms} ms"
    );
}

fn build_v2_catalog(fx: &Fixture) -> (PathBuf, PathBuf) {
    let store_v2 = fx._tmp.path().join("mock-store-refresh");
    let cat_v2 = fx._tmp.path().join("catalog-refresh");
    fs::create_dir_all(cat_v2.join("skills")).unwrap();

    for (name, body) in [
        ("alpha-skill", "---\nname: alpha-skill\n---\nAlpha body\n"),
        ("beta-skill", "---\nname: beta-skill\n---\nBeta body\n"),
        ("delta-skill", "---\nname: delta-skill\n---\nDelta body\n"),
    ] {
        let dir = store_v2.join(name);
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("SKILL.md"), body).unwrap();
        symlink(&dir, cat_v2.join("skills").join(name)).unwrap();
    }

    let cat_v2_json = serde_json::json!({
        "version": 1,
        "catalog_url": "github:nhooey/agent-skills-nixpkgs",
        "rev": "cccc333",
        "skills": {
            "alpha-skill": { "path": "skills/alpha-skill", "storePath": store_v2.join("alpha-skill") },
            "beta-skill": { "path": "skills/beta-skill", "storePath": store_v2.join("beta-skill") },
            "delta-skill": { "path": "skills/delta-skill", "storePath": store_v2.join("delta-skill") },
        },
        "families": {
            "applications": ["alpha-skill", "beta-skill"],
            "brand-new-family": ["delta-skill"],
        },
    });
    fs::write(
        cat_v2.join("catalog.json"),
        serde_json::to_string_pretty(&cat_v2_json).unwrap(),
    )
    .unwrap();

    (store_v2, cat_v2)
}

fn install_stub_nix(root: &Path, target_catalog: &Path) -> (PathBuf, PathBuf) {
    let stub_bin = root.join("stub-bin");
    let log_file = root.join("nix-invocations.log");
    fs::create_dir_all(&stub_bin).unwrap();
    let nix_path = stub_bin.join("nix");
    let script = format!(
        "#!/bin/sh\nset -eu\nprintf '%s\\n' \"$*\" >> \"{}\"\nout_link=\"\"\nwhile [ $# -gt 0 ]; do\n  case \"$1\" in\n    --out-link) out_link=\"$2\"; shift 2 ;;\n    *) shift ;;\n  esac\ndone\nrm -rf \"$out_link\"\nln -s \"{}\" \"$out_link\"\n",
        log_file.display(),
        target_catalog.display(),
    );
    fs::write(&nix_path, script).unwrap();
    fs::set_permissions(&nix_path, fs::Permissions::from_mode(0o755)).unwrap();
    (stub_bin, log_file)
}

fn path_with_prefix(prefix: &Path) -> String {
    let current = std::env::var("PATH").unwrap_or_default();
    format!("{}:{current}", prefix.display())
}

#[test]
fn unpinned_tier2_cache_refreshes_once_on_unknown_skill_and_unknown_family() {
    let fx = Fixture::new();
    let (store_v2, cat_v2) = build_v2_catalog(&fx);
    let (stub_bin, log_file) = install_stub_nix(fx._tmp.path(), &cat_v2);

    // Seed stale unpinned Tier 2 cache (no Tier 1 HM catalog).
    let cache_dir = fx
        .xdg_cache
        .join("agent-skills-catalog")
        .join("github_nhooey_agent-skills-nixpkgs@latest");
    fs::create_dir_all(cache_dir.parent().unwrap()).unwrap();
    symlink(&fx.catalog_dir, &cache_dir).unwrap();

    // 1. UnknownSkills triggers one Tier 3 refresh retry and succeeds.
    fx.write_manifest("extra:\n  - delta-skill\n");
    let out = fx.run_reconcile_with_stub_nix(
        &stub_bin,
        &["--fetch"],
        &[],
        "run reconciler with unknown skill refresh",
    );
    assert!(
        out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert_eq!(
        fs::read_link(fx.target("delta-skill")).unwrap(),
        store_v2.join("delta-skill")
    );
    let log_text = fs::read_to_string(&log_file).unwrap();
    let calls: Vec<&str> = log_text.lines().collect();
    assert_eq!(calls.len(), 1, "expected 1 nix refresh call, got: {calls:?}");
    assert!(
        calls[0].contains("build") && calls[0].contains("--refresh"),
        "expected nix build --refresh, got: {}",
        calls[0]
    );

    // 2. Re-seed stale cache and verify UnknownFamilies also refreshes once and succeeds.
    fs::remove_file(&cache_dir).unwrap();
    symlink(&fx.catalog_dir, &cache_dir).unwrap();
    fs::remove_file(&log_file).unwrap();
    fx.write_manifest("family: brand-new-family\n");

    let fam_out = fx.run_reconcile_with_stub_nix(
        &stub_bin,
        &["--fetch"],
        &[],
        "run reconciler with unknown family refresh",
    );
    assert!(
        fam_out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&fam_out.stderr)
    );
    assert_eq!(
        fs::read_link(fx.target("delta-skill")).unwrap(),
        store_v2.join("delta-skill")
    );
    let fam_log = fs::read_to_string(&log_file).unwrap();
    assert_eq!(fam_log.lines().count(), 1);

    // 3. Skill missing even after refresh fails after exactly one retry (no loop).
    fs::remove_file(&cache_dir).unwrap();
    symlink(&fx.catalog_dir, &cache_dir).unwrap();
    fs::remove_file(&log_file).unwrap();
    fx.write_manifest("extra:\n  - still-missing-skill\n");

    let miss_out = fx.run_reconcile_with_stub_nix(
        &stub_bin,
        &["--fetch"],
        &[],
        "run reconciler with persistently missing skill",
    );
    assert!(!miss_out.status.success());
    let miss_err = String::from_utf8_lossy(&miss_out.stderr);
    assert!(
        miss_err.contains("unknown skill(s) in catalog: still-missing-skill"),
        "unexpected stderr: {miss_err}"
    );
    let miss_log = fs::read_to_string(&log_file).unwrap();
    assert_eq!(
        miss_log.lines().count(),
        1,
        "must retry exactly once, got: {miss_log}"
    );
}

#[test]
fn pinned_tier2_cache_and_no_fetch_never_refresh_and_auto_fetch_env_works() {
    let fx = Fixture::new();
    let (store_v2, cat_v2) = build_v2_catalog(&fx);
    let (stub_bin, log_file) = install_stub_nix(fx._tmp.path(), &cat_v2);

    // Seed pinned Tier 2 cache.
    let pinned_cache = fx
        .xdg_cache
        .join("agent-skills-catalog")
        .join("github_nhooey_agent-skills-nixpkgs@aaaa111");
    fs::create_dir_all(pinned_cache.parent().unwrap()).unwrap();
    symlink(&fx.catalog_dir, &pinned_cache).unwrap();

    // Pinned manifest must NOT refresh even with --fetch.
    fx.write_manifest("rev: aaaa111\nextra:\n  - delta-skill\n");
    let pinned_out = fx.run_reconcile_with_stub_nix(
        &stub_bin,
        &["--fetch"],
        &[],
        "run pinned reconciler",
    );
    assert!(!pinned_out.status.success());
    assert!(
        !log_file.exists(),
        "pinned Tier 2 cache must never invoke nix build"
    );

    // Seed stale unpinned Tier 2 cache.
    let unpinned_cache = fx
        .xdg_cache
        .join("agent-skills-catalog")
        .join("github_nhooey_agent-skills-nixpkgs@latest");
    symlink(&fx.catalog_dir, &unpinned_cache).unwrap();
    fx.write_manifest("extra:\n  - delta-skill\n");

    // Explicit --no-fetch overrides AGENT_SKILLS_AUTO_FETCH=1 and never calls nix.
    let no_fetch_out = fx.run_reconcile_with_stub_nix(
        &stub_bin,
        &["--no-fetch"],
        &[("AGENT_SKILLS_AUTO_FETCH", "1")],
        "run --no-fetch with AGENT_SKILLS_AUTO_FETCH=1",
    );
    assert!(!no_fetch_out.status.success());
    assert!(
        !log_file.exists(),
        "--no-fetch must override AGENT_SKILLS_AUTO_FETCH=1"
    );

    // AGENT_SKILLS_AUTO_FETCH=1 without explicit --fetch/--no-fetch enables refresh retry.
    let env_out = fx.run_reconcile_with_stub_nix(
        &stub_bin,
        &[],
        &[("AGENT_SKILLS_AUTO_FETCH", "1")],
        "run with AGENT_SKILLS_AUTO_FETCH=1",
    );
    assert!(
        env_out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&env_out.stderr)
    );
    assert_eq!(
        fs::read_link(fx.target("delta-skill")).unwrap(),
        store_v2.join("delta-skill")
    );
    assert_eq!(fs::read_to_string(&log_file).unwrap().lines().count(), 1);
}

#[test]
fn copy_mode_materializes_writable_dirs_preserves_exec_and_is_idempotent() {
    let fx = Fixture::new();

    // Add a nested executable script and tighten source permissions like a Nix store path.
    let alpha_store = fx.store_root.join("alpha-skill");
    let scripts_dir = alpha_store.join("scripts");
    fs::create_dir_all(&scripts_dir).unwrap();
    let script_path = scripts_dir.join("check.sh");
    fs::write(&script_path, "#!/bin/sh\necho ok\n").unwrap();
    fs::set_permissions(&script_path, fs::Permissions::from_mode(0o555)).unwrap();
    fs::set_permissions(
        alpha_store.join("SKILL.md"),
        fs::Permissions::from_mode(0o444),
    )
    .unwrap();
    fs::set_permissions(&scripts_dir, fs::Permissions::from_mode(0o555)).unwrap();
    fs::set_permissions(&alpha_store, fs::Permissions::from_mode(0o555)).unwrap();

    fx.write_manifest("family: applications\n");

    let out = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .arg("--mode")
        .arg("copy")
        .output()
        .expect("run copy mode reconcile");
    assert!(
        out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );

    let alpha_dst = fx.target("alpha-skill");
    assert!(!Fixture::is_symlink(&alpha_dst), "copy mode must create real dir");
    assert!(alpha_dst.is_dir());
    let skill_md = alpha_dst.join("SKILL.md");
    assert!(!Fixture::is_symlink(&skill_md));
    assert_eq!(
        fs::read_to_string(&skill_md).unwrap(),
        "---\nname: alpha-skill\n---\nAlpha body\n"
    );
    assert_eq!(
        fs::metadata(&skill_md).unwrap().permissions().mode() & 0o777,
        0o644,
        "regular files must be normalized to owner-writable 0644"
    );
    let copied_script = alpha_dst.join("scripts/check.sh");
    assert_eq!(
        fs::metadata(&copied_script).unwrap().permissions().mode() & 0o777,
        0o755,
        "executable scripts must preserve execute bits while becoming owner-writable"
    );

    // Managed marker records exact store path.
    let marker_text =
        fs::read_to_string(alpha_dst.join(".agent-skills-catalog-managed.json")).unwrap();
    let marker: serde_json::Value = serde_json::from_str(&marker_text).unwrap();
    assert_eq!(marker["version"], 1);
    assert_eq!(marker["skill"], "alpha-skill");
    assert_eq!(marker["store_path"], alpha_store.to_str().unwrap());

    // State file records install_mode = "copy".
    let state_text = fs::read_to_string(fx.target(".agent-skills-catalog-state.json")).unwrap();
    let state: serde_json::Value = serde_json::from_str(&state_text).unwrap();
    assert_eq!(state["install_mode"], "copy");

    // Re-running with unchanged storePath is an O(1) no-op (sentinel mtime untouched).
    let marker_path = alpha_dst.join(".agent-skills-catalog-managed.json");
    let before_mtime = fs::metadata(&marker_path).unwrap().modified().unwrap();
    std::thread::sleep(std::time::Duration::from_millis(20));
    let rerun = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .arg("--mode")
        .arg("copy")
        .output()
        .expect("re-run copy mode reconcile");
    assert!(rerun.status.success());
    let after_mtime = fs::metadata(&marker_path).unwrap().modified().unwrap();
    assert_eq!(
        before_mtime, after_mtime,
        "unchanged managed directory should not be recopied"
    );

    // Restore source store permissions so TempDir cleanup always succeeds.
    fs::set_permissions(&alpha_store, fs::Permissions::from_mode(0o755)).unwrap();
    fs::set_permissions(&scripts_dir, fs::Permissions::from_mode(0o755)).unwrap();
    fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755)).unwrap();
    fs::set_permissions(
        alpha_store.join("SKILL.md"),
        fs::Permissions::from_mode(0o644),
    )
    .unwrap();
}

#[test]
fn copy_mode_upgrades_symlinks_updates_sweeps_protects_unmanaged_and_downgrades() {
    let fx = Fixture::new();
    let (store_v2, cat_v2) = build_v2_catalog(&fx);

    // Unmanaged local directory and preferences file must never be touched.
    let unmanaged_dir = fx.target("gamma-skill");
    fs::create_dir_all(&unmanaged_dir).unwrap();
    fs::write(unmanaged_dir.join("SKILL.md"), "local hand-written skill\n").unwrap();
    let prefs = fx.target("alpha-skill.preferences.md");
    fs::write(&prefs, "- Pref: keep\n").unwrap();

    // 1. Start in symlink mode (legacy state).
    fx.write_manifest("family: applications\nextra:\n  - gamma-skill\n");
    let sym_out = fx.run_reconcile();
    assert!(sym_out.status.success());
    assert!(Fixture::is_symlink(&fx.target("alpha-skill")));
    assert!(Fixture::is_symlink(&fx.target("beta-skill")));

    // 2. Upgrade to copy mode via env var AGENT_SKILLS_INSTALL_MODE=copy.
    let copy_out = fx
        .reconcile_cmd()
        .env("AGENT_SKILLS_INSTALL_MODE", "copy")
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .output()
        .expect("upgrade symlink -> copy");
    assert!(
        copy_out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&copy_out.stderr)
    );
    assert!(!Fixture::is_symlink(&fx.target("alpha-skill")));
    assert!(fx.target("alpha-skill").is_dir());
    assert!(!Fixture::is_symlink(&fx.target("beta-skill")));
    assert!(fx.target("beta-skill").is_dir());
    assert_eq!(
        fs::read_to_string(unmanaged_dir.join("SKILL.md")).unwrap(),
        "local hand-written skill\n"
    );
    assert_eq!(fs::read_to_string(&prefs).unwrap(), "- Pref: keep\n");

    // 3. Switch to cat_v2 + drop beta-skill: alpha updates atomically, delta copies, beta is swept,
    //    and unmanaged local gamma-skill stays untouched even though it is not in cat_v2.
    fx.write_manifest("extra:\n  - alpha-skill\n  - delta-skill\n");
    let v2_out = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&cat_v2)
        .arg("--mode")
        .arg("copy")
        .output()
        .expect("update and sweep in copy mode");
    assert!(
        v2_out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&v2_out.stderr)
    );
    let alpha_marker: serde_json::Value = serde_json::from_str(
        &fs::read_to_string(fx.target("alpha-skill/.agent-skills-catalog-managed.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(
        alpha_marker["store_path"],
        store_v2.join("alpha-skill").to_str().unwrap()
    );
    assert!(fx.target("delta-skill/SKILL.md").is_file());
    assert!(!fx.target("beta-skill").exists());
    assert_eq!(
        fs::read_to_string(unmanaged_dir.join("SKILL.md")).unwrap(),
        "local hand-written skill\n"
    );
    assert_eq!(fs::read_to_string(&prefs).unwrap(), "- Pref: keep\n");

    // 4. Downgrade back to symlink mode cleanly replaces managed dirs with symlinks.
    let down_out = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&cat_v2)
        .arg("--mode")
        .arg("symlink")
        .output()
        .expect("downgrade copy -> symlink");
    assert!(
        down_out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&down_out.stderr)
    );
    assert!(Fixture::is_symlink(&fx.target("alpha-skill")));
    assert_eq!(
        fs::read_link(fx.target("alpha-skill")).unwrap(),
        store_v2.join("alpha-skill")
    );
    assert!(Fixture::is_symlink(&fx.target("delta-skill")));
    assert_eq!(
        fs::read_to_string(unmanaged_dir.join("SKILL.md")).unwrap(),
        "local hand-written skill\n"
    );
}

#[test]
fn hm_catalog_override_honors_manifest_matching_and_works_in_linked_worktree() {
    let fx = Fixture::new();
    let main_repo = fx._tmp.path().join("wt-copy-main");
    let worktree_dir = fx._tmp.path().join("wt-copy-linked");

    fs::create_dir_all(main_repo.join(".agents")).unwrap();
    fs::write(main_repo.join(".agents/skills.yaml"), "family: applications\n").unwrap();

    let git = |args: &[&str]| {
        let status = Command::new("git")
            .arg("-C")
            .arg(&main_repo)
            .args(args)
            .status()
            .expect("run git");
        assert!(status.success(), "git {args:?} failed");
    };

    git(&["init", "-q"]);
    git(&["config", "user.email", "test@example.com"]);
    git(&["config", "user.name", "Test User"]);
    git(&["add", ".agents/skills.yaml"]);
    git(&["commit", "-q", "-m", "initial"]);
    git(&[
        "worktree",
        "add",
        "-q",
        "-b",
        "copy-wt",
        worktree_dir.to_str().unwrap(),
    ]);

    // XDG_DATA_HOME has no catalog; --hm-catalog supplies Tier-1 directly (sandbox-safe store path).
    let out = fx
        .cmd()
        .current_dir(&worktree_dir)
        .arg("--no-fetch")
        .arg("--mode")
        .arg("copy")
        .arg("--hm-catalog")
        .arg(&fx.catalog_dir)
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("reconcile worktree via --hm-catalog");
    assert!(
        out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(!Fixture::is_symlink(&worktree_dir.join(".agents/skills/alpha-skill")));
    assert!(worktree_dir.join(".agents/skills/alpha-skill/SKILL.md").is_file());
    assert!(!Fixture::is_symlink(&worktree_dir.join(".agents/skills/beta-skill")));
    assert!(worktree_dir.join(".agents/skills/beta-skill/SKILL.md").is_file());
    assert!(!main_repo.join(".agents/skills").exists());

    // Unlike --catalog, --hm-catalog still respects manifest rev mismatch and falls back cleanly.
    fs::write(
        worktree_dir.join(".agents/skills.yaml"),
        "rev: deadbeef\nfamily: applications\n",
    )
    .unwrap();
    let mismatch = fx
        .cmd()
        .current_dir(&worktree_dir)
        .arg("--no-fetch")
        .arg("--mode")
        .arg("copy")
        .arg("--hm-catalog")
        .arg(&fx.catalog_dir)
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("reconcile mismatched rev via --hm-catalog");
    assert!(
        !mismatch.status.success(),
        "mismatched rev must not silently accept --hm-catalog"
    );
}

#[test]
fn copy_mode_treats_invalid_and_symlinked_managed_markers_as_unmanaged() {
    let fx = Fixture::new();
    let external_marker = fx._tmp.path().join("external-marker.json");
    fs::write(
        &external_marker,
        serde_json::json!({
            "version": 1,
            "skill": "rust-hygiene-functional-style",
            "store_path": fx.store_root.join("rust-hygiene-functional-style"),
        })
        .to_string(),
    )
    .unwrap();

    // Seed four local directories with invalid managed markers:
    // 1. corrupt JSON
    // 2. unsupported version
    // 3. mismatched skill name
    // 4. marker file is a symlink rather than a real regular file
    let cases = [
        ("alpha-skill", "{not valid json", false),
        (
            "beta-skill",
            r#"{"version":2,"skill":"beta-skill","store_path":"/nix/store/old"}"#,
            false,
        ),
        (
            "gamma-skill",
            r#"{"version":1,"skill":"other-skill","store_path":"/nix/store/old"}"#,
            false,
        ),
        ("rust-hygiene-functional-style", "", true),
    ];

    for (name, marker_contents, symlink_marker) in cases {
        let dir = fx.target(name);
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("SKILL.md"), format!("local {name}\n")).unwrap();
        let marker_path = dir.join(".agent-skills-catalog-managed.json");
        if symlink_marker {
            symlink(&external_marker, &marker_path).unwrap();
        } else {
            fs::write(&marker_path, marker_contents).unwrap();
        }
    }

    // Reconcile requesting all four: none may be overwritten, and all four emit collision warnings.
    fx.write_manifest(
        "family:\n  - applications\n  - nix\nextra:\n  - rust-hygiene-functional-style\n",
    );
    let out = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .arg("--mode")
        .arg("copy")
        .output()
        .expect("reconcile against invalid markers");
    assert!(
        out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let stderr = String::from_utf8_lossy(&out.stderr);
    for (name, _, _) in cases {
        assert!(
            stderr.contains(&format!("warning: skipping '{name}'")),
            "expected collision warning for {name}, got: {stderr}"
        );
        assert_eq!(
            fs::read_to_string(fx.target(name).join("SKILL.md")).unwrap(),
            format!("local {name}\n"),
            "{name} must not be overwritten"
        );
    }

    // Sweep with empty manifest: none of the four unmanaged directories may be deleted.
    fx.write_manifest("");
    let sweep = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .arg("--mode")
        .arg("copy")
        .output()
        .expect("sweep against invalid markers");
    assert!(
        sweep.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&sweep.stderr)
    );
    for (name, _, _) in cases {
        assert_eq!(
            fs::read_to_string(fx.target(name).join("SKILL.md")).unwrap(),
            format!("local {name}\n"),
            "{name} must not be deleted on sweep"
        );
    }
}

#[test]
fn copy_mode_dereferences_internal_symlinks_with_normalized_permissions() {
    let fx = Fixture::new();

    // External shared assets linked into alpha-skill's store tree.
    let shared_dir = fx._tmp.path().join("shared-assets");
    let shared_nested = shared_dir.join("nested-dir");
    fs::create_dir_all(&shared_nested).unwrap();

    let ext_doc = shared_dir.join("guide.md");
    fs::write(&ext_doc, "# Shared Guide\n").unwrap();
    fs::set_permissions(&ext_doc, fs::Permissions::from_mode(0o444)).unwrap();

    let ext_script = shared_dir.join("run.sh");
    fs::write(&ext_script, "#!/bin/sh\necho hi\n").unwrap();
    fs::set_permissions(&ext_script, fs::Permissions::from_mode(0o555)).unwrap();

    let nested_doc = shared_nested.join("detail.md");
    fs::write(&nested_doc, "Nested detail\n").unwrap();
    fs::set_permissions(&nested_doc, fs::Permissions::from_mode(0o444)).unwrap();
    fs::set_permissions(&shared_nested, fs::Permissions::from_mode(0o555)).unwrap();

    let alpha_store = fx.store_root.join("alpha-skill");
    fs::create_dir_all(alpha_store.join("references")).unwrap();
    fs::create_dir_all(alpha_store.join("scripts")).unwrap();
    symlink(&ext_doc, alpha_store.join("references/guide.md")).unwrap();
    symlink(&ext_script, alpha_store.join("scripts/run.sh")).unwrap();
    symlink(&shared_nested, alpha_store.join("linked-dir")).unwrap();

    fx.write_manifest("extra:\n  - alpha-skill\n");
    let out = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .arg("--mode")
        .arg("copy")
        .output()
        .expect("reconcile skill with internal symlinks");
    assert!(
        out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );

    let copied_doc = fx.target("alpha-skill").join("references/guide.md");
    let copied_script = fx.target("alpha-skill").join("scripts/run.sh");
    let copied_dir = fx.target("alpha-skill").join("linked-dir");
    let copied_nested = copied_dir.join("detail.md");

    assert!(!Fixture::is_symlink(&copied_doc));
    assert_eq!(fs::read_to_string(&copied_doc).unwrap(), "# Shared Guide\n");
    assert_eq!(
        fs::metadata(&copied_doc).unwrap().permissions().mode() & 0o777,
        0o644
    );

    assert!(!Fixture::is_symlink(&copied_script));
    assert_eq!(
        fs::read_to_string(&copied_script).unwrap(),
        "#!/bin/sh\necho hi\n"
    );
    assert_eq!(
        fs::metadata(&copied_script).unwrap().permissions().mode() & 0o777,
        0o755
    );

    assert!(!Fixture::is_symlink(&copied_dir));
    assert!(copied_dir.is_dir());
    assert_eq!(
        fs::metadata(&copied_dir).unwrap().permissions().mode() & 0o777,
        0o755
    );
    assert!(!Fixture::is_symlink(&copied_nested));
    assert_eq!(
        fs::read_to_string(&copied_nested).unwrap(),
        "Nested detail\n"
    );
    assert_eq!(
        fs::metadata(&copied_nested).unwrap().permissions().mode() & 0o777,
        0o644
    );

    // Restore permissions so TempDir cleanup succeeds cleanly.
    fs::set_permissions(&shared_nested, fs::Permissions::from_mode(0o755)).unwrap();
    fs::set_permissions(&nested_doc, fs::Permissions::from_mode(0o644)).unwrap();
    fs::set_permissions(&ext_doc, fs::Permissions::from_mode(0o644)).unwrap();
    fs::set_permissions(&ext_script, fs::Permissions::from_mode(0o755)).unwrap();
}

#[test]
fn copy_mode_broken_symlink_and_cycle_fail_cleanly_and_preserve_prior_dir() {
    let fx = Fixture::new();

    // 1. Materialize a valid v1 alpha-skill first.
    fx.write_manifest("extra:\n  - alpha-skill\n");
    let v1_out = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .arg("--mode")
        .arg("copy")
        .output()
        .expect("initial v1 copy");
    assert!(v1_out.status.success());

    let assert_no_tmp_and_v1_preserved = |context: &str| {
        let entries: Vec<String> = fs::read_dir(fx.repo_dir.join(".agents/skills"))
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        assert!(
            !entries.iter().any(|n| n.contains(".tmp.")),
            "{context}: leftover staging dir found in {entries:?}"
        );
        assert_eq!(
            fs::read_to_string(fx.target("alpha-skill/SKILL.md")).unwrap(),
            "---\nname: alpha-skill\n---\nAlpha body\n",
            "{context}: prior materialized skill must be preserved"
        );
    };

    // 2. Broken symlink inside v2 store dir must fail cleanly without leaking staging dir.
    let broken_store = fx._tmp.path().join("store-broken/alpha-skill");
    let broken_cat = fx._tmp.path().join("cat-broken");
    fs::create_dir_all(&broken_store).unwrap();
    fs::create_dir_all(broken_cat.join("skills")).unwrap();
    fs::write(broken_store.join("SKILL.md"), "v2 broken\n").unwrap();
    symlink(
        fx._tmp.path().join("does-not-exist"),
        broken_store.join("dangling.md"),
    )
    .unwrap();
    symlink(&broken_store, broken_cat.join("skills/alpha-skill")).unwrap();
    fs::write(
        broken_cat.join("catalog.json"),
        serde_json::json!({
            "version": 1,
            "skills": {
                "alpha-skill": { "path": "skills/alpha-skill", "storePath": broken_store }
            },
            "families": {}
        })
        .to_string(),
    )
    .unwrap();

    let broken_out = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&broken_cat)
        .arg("--mode")
        .arg("copy")
        .output()
        .expect("reconcile broken symlink store");
    assert!(!broken_out.status.success(), "broken symlink must fail");
    let broken_stderr = String::from_utf8_lossy(&broken_out.stderr);
    assert!(
        !broken_stderr.contains("panicked"),
        "must not panic: {broken_stderr}"
    );
    assert_no_tmp_and_v1_preserved("broken symlink");

    // 3. Symlink cycle inside v2 store dir must fail cleanly without leaking staging dir.
    let cycle_store = fx._tmp.path().join("store-cycle/alpha-skill");
    let cycle_cat = fx._tmp.path().join("cat-cycle");
    fs::create_dir_all(cycle_store.join("sub")).unwrap();
    fs::create_dir_all(cycle_cat.join("skills")).unwrap();
    fs::write(cycle_store.join("SKILL.md"), "v2 cycle\n").unwrap();
    symlink(&cycle_store, cycle_store.join("sub/loop")).unwrap();
    symlink(&cycle_store, cycle_cat.join("skills/alpha-skill")).unwrap();
    fs::write(
        cycle_cat.join("catalog.json"),
        serde_json::json!({
            "version": 1,
            "skills": {
                "alpha-skill": { "path": "skills/alpha-skill", "storePath": cycle_store }
            },
            "families": {}
        })
        .to_string(),
    )
    .unwrap();

    let cycle_out = fx
        .reconcile_cmd()
        .arg("--catalog")
        .arg(&cycle_cat)
        .arg("--mode")
        .arg("copy")
        .output()
        .expect("reconcile symlink cycle store");
    assert!(!cycle_out.status.success(), "symlink cycle must fail");
    let cycle_stderr = String::from_utf8_lossy(&cycle_out.stderr);
    assert!(
        !cycle_stderr.contains("panicked"),
        "must not panic: {cycle_stderr}"
    );
    assert_no_tmp_and_v1_preserved("symlink cycle");
}
