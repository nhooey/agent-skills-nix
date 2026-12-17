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

    fn run_reconcile(&self) -> Output {
        self.cmd()
            .arg("--manifest")
            .arg(self.repo_dir.join(".agents/skills.yaml"))
            .arg("--catalog")
            .arg(&self.catalog_dir)
            .arg("--target")
            .arg(self.repo_dir.join(".agents/skills"))
            .arg("--home-skills")
            .arg(&self.home_skills)
            .output()
            .expect("spawn reconciler")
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
        .cmd()
        .arg("--quiet")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--catalog")
        .arg(&fx.catalog_dir)
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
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
        .cmd()
        .arg("--no-fetch")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("run tier 1");
    assert!(t1.status.success(), "stderr: {}", String::from_utf8_lossy(&t1.stderr));
    assert!(Fixture::is_symlink(&fx.target("alpha-skill")));

    // Pinned rev that doesn't match Tier 1 misses Tier 1 and fails with nudge under --no-fetch
    fx.write_manifest("rev: bbbb222\nfamily: applications\n");
    let miss = fx
        .cmd()
        .arg("--no-fetch")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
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
        .cmd()
        .arg("--no-fetch")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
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
    let out = fx
        .cmd()
        .env("PATH", path_with_prefix(&stub_bin))
        .arg("--fetch")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("run reconciler with unknown skill refresh");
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

    let fam_out = fx
        .cmd()
        .env("PATH", path_with_prefix(&stub_bin))
        .arg("--fetch")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("run reconciler with unknown family refresh");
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

    let miss_out = fx
        .cmd()
        .env("PATH", path_with_prefix(&stub_bin))
        .arg("--fetch")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("run reconciler with persistently missing skill");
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
    let pinned_out = fx
        .cmd()
        .env("PATH", path_with_prefix(&stub_bin))
        .arg("--fetch")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("run pinned reconciler");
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
    let no_fetch_out = fx
        .cmd()
        .env("PATH", path_with_prefix(&stub_bin))
        .env("AGENT_SKILLS_AUTO_FETCH", "1")
        .arg("--no-fetch")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("run --no-fetch with AGENT_SKILLS_AUTO_FETCH=1");
    assert!(!no_fetch_out.status.success());
    assert!(
        !log_file.exists(),
        "--no-fetch must override AGENT_SKILLS_AUTO_FETCH=1"
    );

    // AGENT_SKILLS_AUTO_FETCH=1 without explicit --fetch/--no-fetch enables refresh retry.
    let env_out = fx
        .cmd()
        .env("PATH", path_with_prefix(&stub_bin))
        .env("AGENT_SKILLS_AUTO_FETCH", "1")
        .arg("--manifest")
        .arg(fx.repo_dir.join(".agents/skills.yaml"))
        .arg("--target")
        .arg(fx.repo_dir.join(".agents/skills"))
        .arg("--home-skills")
        .arg(&fx.home_skills)
        .output()
        .expect("run with AGENT_SKILLS_AUTO_FETCH=1");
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
