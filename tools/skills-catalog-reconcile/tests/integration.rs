use std::fs;
use std::os::unix::fs::symlink;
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
}

impl Fixture {
    fn new() -> Self {
        let tmp = TempDir::new().expect("create tempdir");
        let store_root = tmp.path().join("mock-store");
        let catalog_dir = tmp.path().join("catalog");
        let home_skills = tmp.path().join("home-skills");
        let repo_dir = tmp.path().join("repo");

        fs::create_dir_all(&store_root).unwrap();
        fs::create_dir_all(catalog_dir.join("skills")).unwrap();
        fs::create_dir_all(&home_skills).unwrap();
        fs::create_dir_all(repo_dir.join(".agents")).unwrap();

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
        }
    }

    fn bin() -> &'static str {
        env!("CARGO_BIN_EXE_agent-skills-catalog-reconcile")
    }

    fn write_manifest(&self, yaml: &str) {
        fs::write(self.repo_dir.join(".agents/skills.yaml"), yaml).unwrap();
    }

    fn run_reconcile(&self) -> Output {
        Command::new(Self::bin())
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
fn reconciles_single_family_and_extra_to_exact_store_path_symlinks() {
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
    // alpha-skill matches by resolved storePath
    symlink(
        fx.store_root.join("alpha-skill"),
        fx.home_skills.join("alpha-skill"),
    )
    .unwrap();

    // beta-skill is a separate directory with identical SKILL.md bytes
    fs::create_dir_all(fx.home_skills.join("beta-skill")).unwrap();
    fs::copy(
        fx.store_root.join("beta-skill/SKILL.md"),
        fx.home_skills.join("beta-skill/SKILL.md"),
    )
    .unwrap();

    // gamma-skill exists in ~/.agents/skills/ with DIFFERENT SKILL.md (must NOT dedup)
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
fn warns_and_preserves_non_symlink_directory_on_collision() {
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

    let out = Command::new(Fixture::bin())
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

    // Valid catalog directory passes
    let ok = Command::new(Fixture::bin())
        .arg("verify-catalog")
        .arg(&fx.catalog_dir)
        .output()
        .expect("run verify-catalog");
    assert!(ok.status.success(), "stderr: {}", String::from_utf8_lossy(&ok.stderr));

    // Removing a skill's SKILL.md causes verify-catalog to fail
    fs::remove_file(fx.store_root.join("alpha-skill/SKILL.md")).unwrap();
    let bad_md = Command::new(Fixture::bin())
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

    let out = Command::new(Fixture::bin())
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

    // Warm up once, then measure 5 steady-state invocations.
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
