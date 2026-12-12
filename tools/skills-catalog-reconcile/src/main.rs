//! Thin CLI & I/O shell for `agent-skills-catalog-reconcile`.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand};
use etcetera::base_strategy::{BaseStrategy, Xdg};

use agent_skills_catalog_reconcile::{
    DesiredLink, ReconcilePlan, SkillEntry, is_deduped, parse_catalog_str, parse_manifest_str,
    plan_reconcile, resolve_skills, validate_catalog,
};

#[derive(Debug, Parser)]
#[command(
    name = "agent-skills-catalog-reconcile",
    about = "Reconcile repo-local .agents/skills/ from .agents/skills.yaml using a pre-built skill catalog."
)]
struct Cli {
    #[command(subcommand)]
    command: Option<Commands>,

    /// Path to repo-local skills manifest.
    #[arg(long, default_value = ".agents/skills.yaml")]
    manifest: PathBuf,

    /// Path to catalog directory or catalog.json.
    #[arg(long)]
    catalog: Option<PathBuf>,

    /// Target directory for repo-local skill symlinks.
    #[arg(long, default_value = ".agents/skills")]
    target: PathBuf,

    /// User-level skills directory used for single-level deduplication.
    #[arg(long)]
    home_skills: Option<PathBuf>,

    /// Validate manifest against catalog.json without mutating target directory.
    #[arg(long)]
    check: bool,
}

#[derive(Debug, Subcommand)]
enum Commands {
    /// Validate a pre-built skill catalog directory or catalog.json against v1 schema.
    VerifyCatalog {
        /// Path to the catalog derivation directory or catalog.json.
        path: PathBuf,
    },
}

fn default_catalog_dir() -> Result<PathBuf> {
    let strategy = Xdg::new().context("unable to determine XDG base directories")?;
    Ok(strategy.data_dir().join("agent-skills-catalog"))
}

fn default_home_skills_dir() -> Result<PathBuf> {
    let strategy = Xdg::new().context("unable to determine home directory")?;
    Ok(strategy.home_dir().join(".agents").join("skills"))
}

fn inspect_home_skill(home_skills_dir: &Path, entry: &SkillEntry) -> bool {
    let home_entry = home_skills_dir.join(&entry.name);
    if !home_entry.exists() {
        return false;
    }

    let home_real = fs::canonicalize(&home_entry).ok();
    let store_real = fs::canonicalize(&entry.store_path).ok();
    if is_deduped(
        entry,
        store_real.as_deref(),
        home_real.as_deref(),
        None,
        None,
    ) {
        return true;
    }

    let home_bytes = fs::read(home_entry.join("SKILL.md")).ok();
    let store_bytes = fs::read(Path::new(&entry.store_path).join("SKILL.md")).ok();
    is_deduped(
        entry,
        store_real.as_deref(),
        home_real.as_deref(),
        home_bytes.as_deref(),
        store_bytes.as_deref(),
    )
}

fn inspect_target_dir(target_dir: &Path) -> Result<(BTreeMap<String, String>, BTreeSet<String>)> {
    if !target_dir.is_dir() {
        return Ok((BTreeMap::new(), BTreeSet::new()));
    }

    let mut symlinks = BTreeMap::new();
    let mut non_symlinks = BTreeSet::new();

    for entry in fs::read_dir(target_dir)
        .with_context(|| format!("failed to read target directory {}", target_dir.display()))?
    {
        let entry = entry.context("failed to read directory entry")?;
        let name = entry.file_name().to_string_lossy().into_owned();
        let file_type = entry
            .file_type()
            .with_context(|| format!("failed to inspect {}", entry.path().display()))?;
        if file_type.is_symlink() {
            let link_target = fs::read_link(entry.path())
                .with_context(|| format!("failed to readlink {}", entry.path().display()))?;
            symlinks.insert(name, link_target.to_string_lossy().into_owned());
        } else {
            non_symlinks.insert(name);
        }
    }

    Ok((symlinks, non_symlinks))
}

fn atomic_symlink(target_dir: &Path, link: &DesiredLink) -> Result<()> {
    let dest = target_dir.join(&link.name);
    let tmp = target_dir.join(format!(".{}.tmp.{}", link.name, std::process::id()));
    if fs::symlink_metadata(&tmp).is_ok() {
        let _ = fs::remove_file(&tmp);
    }
    symlink(&link.target, &tmp)
        .with_context(|| format!("failed to create symlink {}", tmp.display()))?;
    fs::rename(&tmp, &dest)
        .with_context(|| format!("failed to replace symlink {}", dest.display()))
}

fn apply_plan(target_dir: &Path, plan: &ReconcilePlan) -> Result<()> {
    if !plan.create_or_update.is_empty() {
        fs::create_dir_all(target_dir).with_context(|| {
            format!("failed to create target directory {}", target_dir.display())
        })?;
        for link in &plan.create_or_update {
            atomic_symlink(target_dir, link)?;
        }
    }

    for name in &plan.remove_symlinks {
        let path = target_dir.join(name);
        fs::remove_file(&path)
            .with_context(|| format!("failed to remove stale symlink {}", path.display()))?;
    }

    for name in &plan.conflict_non_symlinks {
        eprintln!(
            "agent-skills-catalog-reconcile: warning: skipping '{name}': \
             non-symlink entry already exists at {}",
            target_dir.join(name).display()
        );
    }

    Ok(())
}

fn verify_catalog(path: &Path) -> Result<()> {
    let (catalog_dir, catalog_json) = if path.is_dir() {
        (Some(path), path.join("catalog.json"))
    } else {
        (path.parent(), path.to_path_buf())
    };
    let catalog_text = fs::read_to_string(&catalog_json)
        .with_context(|| format!("catalog not found or unreadable: {}", catalog_json.display()))?;
    let catalog = parse_catalog_str(&catalog_text)?;
    validate_catalog(&catalog)?;

    for (name, entry) in &catalog.skills {
        let store_skill_md = Path::new(&entry.store_path).join("SKILL.md");
        if !store_skill_md.is_file() {
            bail!(
                "catalog skill '{name}' storePath missing SKILL.md: {}",
                store_skill_md.display()
            );
        }
        if let Some(dir) = catalog_dir {
            let rel_skill_md = dir.join(&entry.path).join("SKILL.md");
            if !rel_skill_md.is_file() {
                bail!(
                    "catalog skill '{name}' relative path missing SKILL.md: {}",
                    rel_skill_md.display()
                );
            }
        }
    }

    Ok(())
}

fn run(cli: Cli) -> Result<()> {
    if let Some(Commands::VerifyCatalog { path }) = cli.command {
        return verify_catalog(&path);
    }

    let catalog_path = match cli.catalog {
        Some(path) => path,
        None => default_catalog_dir()?,
    };
    let catalog_json = if catalog_path.is_dir() {
        catalog_path.join("catalog.json")
    } else {
        catalog_path
    };
    let catalog_text = fs::read_to_string(&catalog_json)
        .with_context(|| format!("catalog not found or unreadable: {}", catalog_json.display()))?;
    let catalog = parse_catalog_str(&catalog_text)?;

    let manifest_text = fs::read_to_string(&cli.manifest)
        .with_context(|| format!("manifest not found or unreadable: {}", cli.manifest.display()))?;
    let manifest = parse_manifest_str(&manifest_text)?;

    let resolved = resolve_skills(&manifest, &catalog)?;

    if cli.check {
        return Ok(());
    }

    let home_skills = match cli.home_skills {
        Some(path) => path,
        None => default_home_skills_dir()?,
    };
    let deduped: BTreeSet<String> = resolved
        .iter()
        .filter(|entry| inspect_home_skill(&home_skills, entry))
        .map(|entry| entry.name.clone())
        .collect();

    let (existing_symlinks, existing_non_symlinks) = inspect_target_dir(&cli.target)?;
    let plan = plan_reconcile(
        &resolved,
        &deduped,
        &existing_symlinks,
        &existing_non_symlinks,
    );
    apply_plan(&cli.target, &plan)
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    match run(cli) {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("agent-skills-catalog-reconcile: {err:#}");
            ExitCode::FAILURE
        }
    }
}
