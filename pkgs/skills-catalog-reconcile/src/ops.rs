//! Thin I/O shell for `agent-skills-catalog-reconcile`: 3-tier catalog
//! resolution, personal overrides, atomic symlink reconciliation, state file,
//! `verify-catalog`, `diff`, and 2-step `update`.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::Command;

use anyhow::{Context, Result, bail};
use etcetera::base_strategy::{BaseStrategy, Xdg};
use walkdir::WalkDir;

use crate::audit::{
    SkillFile, SkillTree, diff_catalogs, format_report, parse_user_preferences_md,
};
use crate::{
    Catalog, CatalogState, DesiredLink, Manifest, Overrides, ReconcilePlan, STATE_FILE_NAME,
    SkillEntry, ValidationError, cache_key_for, flake_ref_for, is_deduped, local_catalog_matches,
    merge_overrides, parse_catalog_str, parse_manifest_str, parse_overrides_str, plan_reconcile,
    resolve_skills, should_refresh_unpinned_cache, validate_catalog,
};

pub struct ReconcileOptions {
    pub manifest: PathBuf,
    pub catalog: Option<PathBuf>,
    pub target: PathBuf,
    pub home_skills: Option<PathBuf>,
    pub local_overrides: Option<PathBuf>,
    pub user_overrides: Option<PathBuf>,
    pub check: bool,
    pub fetch: bool,
    pub no_fetch: bool,
    pub quiet: bool,
}

pub struct UpdateOptions {
    pub manifest: PathBuf,
    pub target: PathBuf,
    pub home_skills: Option<PathBuf>,
    pub local_overrides: Option<PathBuf>,
    pub user_overrides: Option<PathBuf>,
    pub current: Option<PathBuf>,
    pub candidate: Option<PathBuf>,
    pub rev: Option<String>,
    pub apply: bool,
    pub quiet: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CatalogSource {
    Explicit,
    Tier1HomeManager,
    Tier2Cache,
    Tier3Fetched,
}

#[derive(Debug, Clone)]
pub struct ResolvedCatalog {
    pub catalog: Catalog,
    pub root_dir: PathBuf,
    pub store_path: String,
    pub source: CatalogSource,
}

pub fn default_hm_catalog_dir() -> Result<PathBuf> {
    let strategy = Xdg::new().context("unable to determine XDG base directories")?;
    Ok(strategy.data_dir().join("agent-skills-catalog"))
}

pub fn default_cache_root_dir() -> Result<PathBuf> {
    let strategy = Xdg::new().context("unable to determine XDG cache directory")?;
    Ok(strategy.cache_dir().join("agent-skills-catalog"))
}

pub fn default_home_skills_dir() -> Result<PathBuf> {
    let strategy = Xdg::new().context("unable to determine home directory")?;
    Ok(strategy.home_dir().join(".agents").join("skills"))
}

pub fn default_user_overrides_path() -> Result<PathBuf> {
    let strategy = Xdg::new().context("unable to determine XDG config directory")?;
    Ok(strategy
        .config_dir()
        .join("agent-skills-nix")
        .join("overrides.yaml"))
}

pub fn default_local_overrides_path(manifest: &Path) -> PathBuf {
    match manifest.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent.join("skills.local.yaml"),
        _ => PathBuf::from(".agents").join("skills.local.yaml"),
    }
}

pub fn load_catalog_from_path(path: &Path) -> Result<ResolvedCatalog> {
    load_catalog_with_source(path, CatalogSource::Explicit)
}

fn load_catalog_with_source(path: &Path, source: CatalogSource) -> Result<ResolvedCatalog> {
    let (root_dir, catalog_json) = if path.is_dir() {
        (path.to_path_buf(), path.join("catalog.json"))
    } else {
        (
            path.parent().unwrap_or_else(|| Path::new(".")).to_path_buf(),
            path.to_path_buf(),
        )
    };
    let catalog_text = fs::read_to_string(&catalog_json)
        .with_context(|| format!("catalog not found or unreadable: {}", catalog_json.display()))?;
    let catalog = parse_catalog_str(&catalog_text)?;
    let store_path = fs::canonicalize(&root_dir)
        .unwrap_or_else(|_| root_dir.clone())
        .to_string_lossy()
        .into_owned();
    Ok(ResolvedCatalog {
        catalog,
        root_dir,
        store_path,
        source,
    })
}

fn nix_build_catalog(flake_ref: &str, out_link: &Path, refresh: bool) -> Result<()> {
    if let Some(parent) = out_link.parent() {
        fs::create_dir_all(parent).with_context(|| {
            format!("failed to create catalog cache directory {}", parent.display())
        })?;
    }
    let mut cmd = Command::new("nix");
    cmd.arg("build");
    if refresh {
        cmd.arg("--refresh");
    }
    let status = cmd
        .arg(flake_ref)
        .arg("--out-link")
        .arg(out_link)
        .status()
        .with_context(|| format!("failed to execute 'nix build {flake_ref}'"))?;
    if !status.success() {
        bail!("'nix build {flake_ref}' exited with status {status}");
    }
    Ok(())
}

fn tier2_cache_path(manifest: &Manifest) -> Result<PathBuf> {
    let cache_root = default_cache_root_dir()?;
    let cache_key = cache_key_for(&manifest.catalog, manifest.rev.as_deref());
    Ok(cache_root.join(cache_key))
}

fn refresh_tier2_catalog(manifest: &Manifest) -> Result<ResolvedCatalog> {
    let cache_path = tier2_cache_path(manifest)?;
    let flake_ref = flake_ref_for(&manifest.catalog, manifest.rev.as_deref());
    nix_build_catalog(&flake_ref, &cache_path, true)?;
    load_catalog_with_source(&cache_path, CatalogSource::Tier3Fetched)
}

/// 3-tier catalog resolution:
/// - Explicit `--catalog` path (if provided)
/// - Tier 1: `$XDG_DATA_HOME/agent-skills-catalog` (local HM catalog)
/// - Tier 2: `$XDG_CACHE_HOME/agent-skills-catalog/<key>` (shared remote cache)
/// - Tier 3: `nix build <catalog>[/<rev>]#catalog --out-link <tier2>` (only when `fetch && !no_fetch`)
pub fn resolve_catalog(
    explicit_catalog: Option<&Path>,
    manifest: &Manifest,
    fetch: bool,
    no_fetch: bool,
) -> Result<ResolvedCatalog> {
    if let Some(path) = explicit_catalog {
        return load_catalog_with_source(path, CatalogSource::Explicit);
    }

    // Tier 1: Local HM catalog
    let hm_dir = default_hm_catalog_dir()?;
    if hm_dir.join("catalog.json").is_file()
        && let Ok(resolved) = load_catalog_with_source(&hm_dir, CatalogSource::Tier1HomeManager)
        && local_catalog_matches(&resolved.catalog, manifest)
    {
        return Ok(resolved);
    }

    // Tier 2: Shared remote cache
    let cache_path = tier2_cache_path(manifest)?;
    if cache_path.join("catalog.json").is_file()
        && let Ok(resolved) = load_catalog_with_source(&cache_path, CatalogSource::Tier2Cache)
    {
        return Ok(resolved);
    }

    // Tier 3: Explicit remote fetch
    if fetch && !no_fetch {
        let flake_ref = flake_ref_for(&manifest.catalog, manifest.rev.as_deref());
        nix_build_catalog(&flake_ref, &cache_path, false)?;
        return load_catalog_with_source(&cache_path, CatalogSource::Tier3Fetched);
    }

    let rev_note = match &manifest.rev {
        Some(r) => format!(" (rev {r})"),
        None => String::new(),
    };
    bail!(
        "no local catalog found for {}{rev_note}; run: nix run github:nhooey/agent-skills-nix#reconcile",
        manifest.catalog
    );
}

fn load_optional_overrides(path: &Path) -> Result<Overrides> {
    if !path.is_file() {
        return Ok(Overrides::default());
    }
    let text = fs::read_to_string(path)
        .with_context(|| format!("failed to read overrides file {}", path.display()))?;
    parse_overrides_str(&text)
        .with_context(|| format!("invalid overrides file {}", path.display()))
}

pub fn load_merged_excludes(
    manifest_path: &Path,
    local_override: Option<&Path>,
    user_override: Option<&Path>,
) -> Result<BTreeSet<String>> {
    let local_path = match local_override {
        Some(p) => p.to_path_buf(),
        None => default_local_overrides_path(manifest_path),
    };
    let user_path = match user_override {
        Some(p) => p.to_path_buf(),
        None => default_user_overrides_path()?,
    };
    let local = load_optional_overrides(&local_path)?;
    let user = load_optional_overrides(&user_path)?;
    Ok(merge_overrides(&[local, user]))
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
        if name == STATE_FILE_NAME {
            continue;
        }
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

fn atomic_symlink_at(dest: &Path, target: &Path) -> Result<()> {
    let parent = dest
        .parent()
        .ok_or_else(|| anyhow::anyhow!("symlink path has no parent: {}", dest.display()))?;
    let file_name = dest
        .file_name()
        .ok_or_else(|| anyhow::anyhow!("symlink path has no filename: {}", dest.display()))?
        .to_string_lossy();
    let tmp = parent.join(format!(".{file_name}.tmp.{}", std::process::id()));
    if fs::symlink_metadata(&tmp).is_ok() {
        let _ = fs::remove_file(&tmp);
    }
    symlink(target, &tmp)
        .with_context(|| format!("failed to create symlink {}", tmp.display()))?;
    fs::rename(&tmp, dest)
        .with_context(|| format!("failed to replace symlink {}", dest.display()))
}

fn atomic_symlink(target_dir: &Path, link: &DesiredLink) -> Result<()> {
    atomic_symlink_at(&target_dir.join(&link.name), Path::new(&link.target))
}

fn write_state_file_if_changed(target_dir: &Path, state: &CatalogState) -> Result<()> {
    let serialized = format!(
        "{}\n",
        serde_json::to_string_pretty(state).context("failed to serialize catalog state")?
    );
    let state_path = target_dir.join(STATE_FILE_NAME);
    if let Ok(existing) = fs::read_to_string(&state_path)
        && existing == serialized
    {
        return Ok(());
    }
    fs::create_dir_all(target_dir).with_context(|| {
        format!("failed to create target directory {}", target_dir.display())
    })?;
    let tmp = target_dir.join(format!(".{STATE_FILE_NAME}.tmp.{}", std::process::id()));
    fs::write(&tmp, serialized)
        .with_context(|| format!("failed to write temporary state file {}", tmp.display()))?;
    fs::rename(&tmp, &state_path)
        .with_context(|| format!("failed to replace state file {}", state_path.display()))
}

fn apply_plan(target_dir: &Path, plan: &ReconcilePlan, quiet: bool) -> Result<()> {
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

    if !quiet {
        for name in &plan.conflict_non_symlinks {
            eprintln!(
                "agent-skills-catalog-reconcile: warning: skipping '{name}': \
                 non-symlink entry already exists at {}",
                target_dir.join(name).display()
            );
        }
    }

    Ok(())
}

pub fn run_reconcile_with_catalog(
    resolved_cat: &ResolvedCatalog,
    manifest: &Manifest,
    opts: &ReconcileOptions,
) -> Result<()> {
    let resolved = resolve_skills(manifest, &resolved_cat.catalog)?;

    if opts.check {
        return Ok(());
    }

    let excluded = load_merged_excludes(
        &opts.manifest,
        opts.local_overrides.as_deref(),
        opts.user_overrides.as_deref(),
    )?;
    let home_skills = match &opts.home_skills {
        Some(p) => p.clone(),
        None => default_home_skills_dir()?,
    };
    let deduped: BTreeSet<String> = resolved
        .iter()
        .filter(|entry| !excluded.contains(&entry.name))
        .filter(|entry| inspect_home_skill(&home_skills, entry))
        .map(|entry| entry.name.clone())
        .collect();

    let (existing_symlinks, existing_non_symlinks) = inspect_target_dir(&opts.target)?;
    let plan = plan_reconcile(
        &resolved,
        &deduped,
        &excluded,
        &existing_symlinks,
        &existing_non_symlinks,
    );
    apply_plan(&opts.target, &plan, opts.quiet)?;

    let active_skills: Vec<String> = resolved
        .iter()
        .filter(|entry| !excluded.contains(&entry.name) && !deduped.contains(&entry.name))
        .map(|entry| entry.name.clone())
        .collect();

    if !active_skills.is_empty() || opts.target.is_dir() {
        let state = CatalogState {
            version: 1,
            catalog_url: resolved_cat
                .catalog
                .catalog_url
                .clone()
                .unwrap_or_else(|| manifest.catalog.clone()),
            rev: resolved_cat
                .catalog
                .rev
                .clone()
                .or_else(|| manifest.rev.clone()),
            catalog_store_path: resolved_cat.store_path.clone(),
            skills: active_skills,
        };
        write_state_file_if_changed(&opts.target, &state)?;
    }

    Ok(())
}

pub fn run_reconcile(opts: ReconcileOptions) -> Result<()> {
    let manifest_text = fs::read_to_string(&opts.manifest).with_context(|| {
        format!(
            "manifest not found or unreadable: {}",
            opts.manifest.display()
        )
    })?;
    let manifest = parse_manifest_str(&manifest_text)?;

    let fetch_enabled = opts.fetch && !opts.no_fetch;
    let resolved_cat = resolve_catalog(
        opts.catalog.as_deref(),
        &manifest,
        opts.fetch,
        opts.no_fetch,
    )?;

    match run_reconcile_with_catalog(&resolved_cat, &manifest, &opts) {
        Ok(()) => Ok(()),
        Err(err) => {
            let from_cached_tier = matches!(
                resolved_cat.source,
                CatalogSource::Tier2Cache | CatalogSource::Tier1HomeManager
            );
            let should_retry = err.downcast_ref::<ValidationError>().is_some_and(|v| {
                should_refresh_unpinned_cache(v, &manifest, from_cached_tier, fetch_enabled)
            });
            if !should_retry {
                return Err(err);
            }

            if !opts.quiet {
                eprintln!(
                    "agent-skills-catalog-reconcile: cached catalog missing requested \
                     skills or families; refreshing {} once",
                    manifest.catalog
                );
            }

            let refreshed_cat = refresh_tier2_catalog(&manifest)?;
            run_reconcile_with_catalog(&refreshed_cat, &manifest, &opts)
        }
    }
}

pub fn verify_catalog(path: &Path) -> Result<()> {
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

fn read_skill_tree(dir: &Path) -> Result<SkillTree> {
    let mut tree = SkillTree::new();
    if !dir.is_dir() {
        return Ok(tree);
    }
    for entry in WalkDir::new(dir).follow_links(true) {
        let entry = entry.with_context(|| format!("failed to walk {}", dir.display()))?;
        if !entry.file_type().is_file() {
            continue;
        }
        let rel = entry
            .path()
            .strip_prefix(dir)
            .unwrap_or(entry.path())
            .to_string_lossy()
            .into_owned();
        let bytes = fs::read(entry.path())
            .with_context(|| format!("failed to read {}", entry.path().display()))?;
        let mode = entry
            .metadata()
            .with_context(|| format!("failed to stat {}", entry.path().display()))?
            .permissions()
            .mode();
        tree.insert(rel, SkillFile { bytes, mode });
    }
    Ok(tree)
}

fn load_catalog_trees(cat: &ResolvedCatalog) -> Result<BTreeMap<String, SkillTree>> {
    let mut trees = BTreeMap::new();
    for (name, entry) in &cat.catalog.skills {
        let store = Path::new(&entry.store_path);
        let dir = if store.is_dir() {
            store.to_path_buf()
        } else {
            cat.root_dir.join(&entry.path)
        };
        trees.insert(name.clone(), read_skill_tree(&dir)?);
    }
    Ok(trees)
}

fn load_user_preferences(target_dir: &Path) -> BTreeMap<String, BTreeMap<String, String>> {
    let mut map = BTreeMap::new();
    let Ok(entries) = fs::read_dir(target_dir) else {
        return map;
    };
    for entry in entries.flatten() {
        let file_name = entry.file_name().to_string_lossy().into_owned();
        if let Some(skill_name) = file_name.strip_suffix(".preferences.md")
            && let Ok(text) = fs::read_to_string(entry.path())
        {
            map.insert(skill_name.to_string(), parse_user_preferences_md(&text));
        }
    }
    map
}

pub fn run_diff(old_path: &Path, new_path: &Path, target_dir: Option<&Path>) -> Result<String> {
    let old_cat = load_catalog_from_path(old_path)?;
    let new_cat = load_catalog_from_path(new_path)?;
    let old_trees = load_catalog_trees(&old_cat)?;
    let new_trees = load_catalog_trees(&new_cat)?;
    let user_prefs = target_dir.map(load_user_preferences).unwrap_or_default();

    let report = diff_catalogs(
        &old_cat.catalog,
        &new_cat.catalog,
        &old_trees,
        &new_trees,
        &user_prefs,
    );
    Ok(format_report(&report))
}

fn load_current_catalog_for_update(
    opts: &UpdateOptions,
    manifest: &Manifest,
) -> Result<Option<ResolvedCatalog>> {
    if let Some(curr) = &opts.current {
        return Ok(Some(load_catalog_from_path(curr)?));
    }

    let state_path = opts.target.join(STATE_FILE_NAME);
    if state_path.is_file()
        && let Ok(text) = fs::read_to_string(&state_path)
        && let Ok(state) = serde_json::from_str::<CatalogState>(&text)
    {
        let p = PathBuf::from(&state.catalog_store_path);
        if p.join("catalog.json").is_file()
            && let Ok(resolved) = load_catalog_from_path(&p)
        {
            return Ok(Some(resolved));
        }
    }

    // Fallback to Tier 1 or Tier 2 if available
    if let Ok(resolved) = resolve_catalog(None, manifest, false, true) {
        return Ok(Some(resolved));
    }
    Ok(None)
}

pub fn run_update(opts: UpdateOptions) -> Result<String> {
    let manifest_text = fs::read_to_string(&opts.manifest).with_context(|| {
        format!(
            "manifest not found or unreadable: {}",
            opts.manifest.display()
        )
    })?;
    let manifest = parse_manifest_str(&manifest_text)?;

    let target_rev = opts.rev.as_deref().or(manifest.rev.as_deref());
    let cache_root = default_cache_root_dir()?;
    let cache_key = cache_key_for(&manifest.catalog, target_rev);
    let active_link = cache_root.join(&cache_key);
    let staging_link = cache_root.join(format!("{cache_key}.candidate"));

    let (candidate_cat, built_staging) = match &opts.candidate {
        Some(path) => (load_catalog_from_path(path)?, false),
        None => {
            let flake_ref = flake_ref_for(&manifest.catalog, target_rev);
            nix_build_catalog(&flake_ref, &staging_link, false)?;
            (load_catalog_from_path(&staging_link)?, true)
        }
    };

    let current_cat = load_current_catalog_for_update(&opts, &manifest)?;
    let empty_cat = Catalog {
        version: 1,
        catalog_url: Some(manifest.catalog.clone()),
        rev: None,
        skills: BTreeMap::new(),
        families: BTreeMap::new(),
    };
    let old_trees = match &current_cat {
        Some(c) => load_catalog_trees(c)?,
        None => BTreeMap::new(),
    };
    let new_trees = load_catalog_trees(&candidate_cat)?;
    let user_prefs = load_user_preferences(&opts.target);

    let report = diff_catalogs(
        current_cat.as_ref().map(|c| &c.catalog).unwrap_or(&empty_cat),
        &candidate_cat.catalog,
        &old_trees,
        &new_trees,
        &user_prefs,
    );
    let mut output = format_report(&report);

    if opts.apply {
        fs::create_dir_all(&cache_root).with_context(|| {
            format!(
                "failed to create catalog cache directory {}",
                cache_root.display()
            )
        })?;
        atomic_symlink_at(&active_link, Path::new(&candidate_cat.store_path))?;
        if built_staging && fs::symlink_metadata(&staging_link).is_ok() {
            let _ = fs::remove_file(&staging_link);
        }
        let reconcile_opts = ReconcileOptions {
            manifest: opts.manifest,
            catalog: None,
            target: opts.target,
            home_skills: opts.home_skills,
            local_overrides: opts.local_overrides,
            user_overrides: opts.user_overrides,
            check: false,
            fetch: false,
            no_fetch: true,
            quiet: opts.quiet,
        };
        run_reconcile_with_catalog(&candidate_cat, &manifest, &reconcile_opts)?;
        output.push_str("\nApplied catalog update.\n");
    } else {
        output.push_str(
            "\nDry run complete. Re-run with 'update --apply' to apply this catalog update.\n",
        );
    }

    Ok(output)
}
