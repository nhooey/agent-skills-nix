//! Thin I/O shell for `agent-skills-catalog-reconcile`: 3-tier catalog
//! resolution, personal overrides, atomic symlink reconciliation, state file,
//! `verify-catalog`, `diff`, and 2-step `update`.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::ErrorKind;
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
    Catalog, CatalogState, DesiredLink, ExistingEntry, InstallMode, MANAGED_DIR_MARKER,
    ManagedDirMarker, Manifest, Overrides, ReconcilePlan, STATE_FILE_NAME, SkillEntry,
    ValidationError, cache_key_for, flake_ref_for, is_deduped, local_catalog_matches,
    merge_overrides, normalized_copied_mode, parse_catalog_str, parse_managed_dir_marker,
    parse_manifest_str, parse_overrides_str, plan_reconcile_with_mode, resolve_skills,
    should_refresh_unpinned_cache, validate_catalog,
};

pub struct ReconcileOptions {
    pub manifest: PathBuf,
    pub catalog: Option<PathBuf>,
    pub hm_catalog: Option<PathBuf>,
    pub target: PathBuf,
    pub home_skills: Option<PathBuf>,
    pub local_overrides: Option<PathBuf>,
    pub user_overrides: Option<PathBuf>,
    pub mode: InstallMode,
    pub check: bool,
    pub fetch: bool,
    pub no_fetch: bool,
    pub quiet: bool,
}

pub struct UpdateOptions {
    pub manifest: PathBuf,
    pub hm_catalog: Option<PathBuf>,
    pub target: PathBuf,
    pub home_skills: Option<PathBuf>,
    pub local_overrides: Option<PathBuf>,
    pub user_overrides: Option<PathBuf>,
    pub current: Option<PathBuf>,
    pub candidate: Option<PathBuf>,
    pub rev: Option<String>,
    pub mode: InstallMode,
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
/// - Tier 1: `--hm-catalog` / `AGENT_SKILLS_HM_CATALOG` or `$XDG_DATA_HOME/agent-skills-catalog`
/// - Tier 2: `$XDG_CACHE_HOME/agent-skills-catalog/<key>` (shared remote cache)
/// - Tier 3: `nix build <catalog>[/<rev>]#catalog --out-link <tier2>` (only when `fetch && !no_fetch`)
pub fn resolve_catalog(
    explicit_catalog: Option<&Path>,
    manifest: &Manifest,
    fetch: bool,
    no_fetch: bool,
) -> Result<ResolvedCatalog> {
    resolve_catalog_with_hm(explicit_catalog, None, manifest, fetch, no_fetch)
}

pub fn resolve_catalog_with_hm(
    explicit_catalog: Option<&Path>,
    hm_catalog: Option<&Path>,
    manifest: &Manifest,
    fetch: bool,
    no_fetch: bool,
) -> Result<ResolvedCatalog> {
    if let Some(path) = explicit_catalog {
        return load_catalog_with_source(path, CatalogSource::Explicit);
    }

    // Tier 1: Local HM catalog (explicit store path or XDG data symlink).
    let hm_dir = match hm_catalog {
        Some(path) => path.to_path_buf(),
        None => default_hm_catalog_dir()?,
    };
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

fn read_valid_managed_dir_marker(dir: &Path, expected_skill: &str) -> Option<ManagedDirMarker> {
    let dir_meta = fs::symlink_metadata(dir).ok()?;
    if dir_meta.file_type().is_symlink() || !dir_meta.is_dir() {
        return None;
    }
    let marker_path = dir.join(MANAGED_DIR_MARKER);
    let marker_meta = fs::symlink_metadata(&marker_path).ok()?;
    if marker_meta.file_type().is_symlink() || !marker_meta.is_file() {
        return None;
    }
    let text = fs::read_to_string(&marker_path).ok()?;
    parse_managed_dir_marker(&text).filter(|marker| marker.skill == expected_skill)
}

fn inspect_target_dir_entries(target_dir: &Path) -> Result<BTreeMap<String, ExistingEntry>> {
    if !target_dir.is_dir() {
        return Ok(BTreeMap::new());
    }

    let mut entries = BTreeMap::new();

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
            entries.insert(
                name,
                ExistingEntry::Symlink(link_target.to_string_lossy().into_owned()),
            );
        } else if file_type.is_dir() {
            match read_valid_managed_dir_marker(&entry.path(), &name) {
                Some(marker) => {
                    entries.insert(name, ExistingEntry::ManagedDir(marker.store_path));
                }
                None => {
                    entries.insert(name, ExistingEntry::Unmanaged);
                }
            }
        } else {
            entries.insert(name, ExistingEntry::Unmanaged);
        }
    }

    Ok(entries)
}

fn remove_dir_all_writable(path: &Path) -> Result<()> {
    match fs::symlink_metadata(path) {
        Err(err) if err.kind() == ErrorKind::NotFound => return Ok(()),
        Err(err) => {
            return Err(err).with_context(|| format!("failed to inspect {}", path.display()));
        }
        Ok(meta) if meta.file_type().is_symlink() || !meta.is_dir() => {
            return fs::remove_file(path)
                .with_context(|| format!("failed to remove {}", path.display()));
        }
        Ok(_) => {}
    }

    let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o755));
    for entry in WalkDir::new(path).follow_links(false).into_iter().flatten() {
        let is_dir = entry.file_type().is_dir();
        if !entry.file_type().is_symlink() {
            let mode = if is_dir { 0o755 } else { 0o644 };
            let _ = fs::set_permissions(entry.path(), fs::Permissions::from_mode(mode));
        }
    }
    fs::remove_dir_all(path)
        .with_context(|| format!("failed to remove directory {}", path.display()))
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

struct StagingDirGuard {
    path: PathBuf,
    armed: bool,
}

impl StagingDirGuard {
    fn new(path: PathBuf) -> Self {
        Self { path, armed: true }
    }

    fn disarm(&mut self) {
        self.armed = false;
    }
}

impl Drop for StagingDirGuard {
    fn drop(&mut self) {
        if self.armed {
            let _ = remove_dir_all_writable(&self.path);
        }
    }
}

fn install_symlink_entry(target_dir: &Path, link: &DesiredLink) -> Result<()> {
    let dest = target_dir.join(&link.name);
    match fs::symlink_metadata(&dest) {
        Err(err) if err.kind() == ErrorKind::NotFound => {
            atomic_symlink_at(&dest, Path::new(&link.target))
        }
        Ok(meta) if meta.file_type().is_symlink() => {
            atomic_symlink_at(&dest, Path::new(&link.target))
        }
        Ok(meta) if meta.is_dir() => {
            if read_valid_managed_dir_marker(&dest, &link.name).is_none() {
                bail!(
                    "refusing to replace unmanaged directory at {}",
                    dest.display()
                );
            }
            let backup = target_dir.join(format!(".{}.old.{}", link.name, std::process::id()));
            remove_dir_all_writable(&backup)?;
            fs::rename(&dest, &backup)
                .with_context(|| format!("failed to stage replacement of {}", dest.display()))?;
            if let Err(err) = atomic_symlink_at(&dest, Path::new(&link.target)) {
                let _ = fs::rename(&backup, &dest);
                return Err(err);
            }
            remove_dir_all_writable(&backup)?;
            Ok(())
        }
        Ok(_) => bail!("refusing to overwrite unmanaged file at {}", dest.display()),
        Err(err) => Err(err).with_context(|| format!("failed to inspect {}", dest.display())),
    }
}

fn materialize_skill_dir(target_dir: &Path, link: &DesiredLink) -> Result<()> {
    let src = Path::new(&link.target);
    if !src.is_dir() {
        bail!(
            "skill '{}' store path is not a directory: {}",
            link.name,
            src.display()
        );
    }

    let pid = std::process::id();
    let staging = target_dir.join(format!(".{}.tmp.{pid}", link.name));
    remove_dir_all_writable(&staging)?;
    let mut staging_guard = StagingDirGuard::new(staging.clone());

    fs::create_dir_all(&staging)
        .with_context(|| format!("failed to create staging directory {}", staging.display()))?;
    fs::set_permissions(&staging, fs::Permissions::from_mode(0o755))
        .with_context(|| format!("failed to set permissions on {}", staging.display()))?;

    for entry in WalkDir::new(src).follow_links(true) {
        let entry = entry.with_context(|| format!("failed to walk {}", src.display()))?;
        let rel = entry
            .path()
            .strip_prefix(src)
            .with_context(|| format!("failed to compute relative path under {}", src.display()))?;
        if rel.as_os_str().is_empty() || rel == Path::new(MANAGED_DIR_MARKER) {
            continue;
        }
        let dst = staging.join(rel);
        if entry.file_type().is_dir() {
            fs::create_dir_all(&dst)
                .with_context(|| format!("failed to create directory {}", dst.display()))?;
            fs::set_permissions(&dst, fs::Permissions::from_mode(0o755))
                .with_context(|| format!("failed to set permissions on {}", dst.display()))?;
        } else if entry.file_type().is_file() {
            if let Some(parent) = dst.parent() {
                fs::create_dir_all(parent).with_context(|| {
                    format!("failed to create parent directory {}", parent.display())
                })?;
            }
            fs::copy(entry.path(), &dst).with_context(|| {
                format!(
                    "failed to copy {} to {}",
                    entry.path().display(),
                    dst.display()
                )
            })?;
            let src_mode = entry
                .metadata()
                .with_context(|| format!("failed to stat {}", entry.path().display()))?
                .permissions()
                .mode();
            let mode = normalized_copied_mode(src_mode, false);
            fs::set_permissions(&dst, fs::Permissions::from_mode(mode))
                .with_context(|| format!("failed to set permissions on {}", dst.display()))?;
        }
    }

    let marker = ManagedDirMarker {
        version: 1,
        skill: link.name.clone(),
        store_path: link.target.clone(),
    };
    let marker_bytes = format!(
        "{}\n",
        serde_json::to_string_pretty(&marker).context("failed to serialize managed marker")?
    );
    let marker_path = staging.join(MANAGED_DIR_MARKER);
    fs::write(&marker_path, marker_bytes)
        .with_context(|| format!("failed to write {}", marker_path.display()))?;
    fs::set_permissions(&marker_path, fs::Permissions::from_mode(0o644))
        .with_context(|| format!("failed to set permissions on {}", marker_path.display()))?;

    let dest = target_dir.join(&link.name);
    match fs::symlink_metadata(&dest) {
        Err(err) if err.kind() == ErrorKind::NotFound => {
            fs::rename(&staging, &dest).with_context(|| {
                format!("failed to move materialized skill into {}", dest.display())
            })?;
            staging_guard.disarm();
        }
        Ok(meta) if meta.file_type().is_symlink() => {
            let old_target = fs::read_link(&dest).ok();
            fs::remove_file(&dest)
                .with_context(|| format!("failed to replace symlink {}", dest.display()))?;
            if let Err(rename_err) = fs::rename(&staging, &dest) {
                if let Some(prev) = old_target {
                    let _ = symlink(&prev, &dest);
                }
                return Err(rename_err).with_context(|| {
                    format!("failed to move materialized skill into {}", dest.display())
                });
            }
            staging_guard.disarm();
        }
        Ok(meta) if meta.is_dir() => {
            if read_valid_managed_dir_marker(&dest, &link.name).is_none() {
                bail!(
                    "refusing to overwrite unmanaged directory at {}",
                    dest.display()
                );
            }
            let backup = target_dir.join(format!(".{}.old.{pid}", link.name));
            remove_dir_all_writable(&backup)?;
            fs::rename(&dest, &backup)
                .with_context(|| format!("failed to stage replacement of {}", dest.display()))?;
            if let Err(rename_err) = fs::rename(&staging, &dest) {
                let _ = fs::rename(&backup, &dest);
                return Err(rename_err).with_context(|| {
                    format!("failed to move materialized skill into {}", dest.display())
                });
            }
            staging_guard.disarm();
            remove_dir_all_writable(&backup)?;
        }
        Ok(_) => {
            bail!("refusing to overwrite unmanaged file at {}", dest.display());
        }
        Err(err) => {
            return Err(err).with_context(|| format!("failed to inspect {}", dest.display()));
        }
    }

    Ok(())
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

fn apply_plan(
    target_dir: &Path,
    plan: &ReconcilePlan,
    mode: InstallMode,
    quiet: bool,
) -> Result<()> {
    if !plan.create_or_update.is_empty() {
        fs::create_dir_all(target_dir).with_context(|| {
            format!("failed to create target directory {}", target_dir.display())
        })?;
        for link in &plan.create_or_update {
            match mode {
                InstallMode::Symlink => install_symlink_entry(target_dir, link)?,
                InstallMode::Copy => materialize_skill_dir(target_dir, link)?,
            }
        }
    }

    for name in &plan.remove_symlinks {
        let path = target_dir.join(name);
        fs::remove_file(&path)
            .with_context(|| format!("failed to remove stale symlink {}", path.display()))?;
    }

    for name in &plan.remove_managed_dirs {
        let path = target_dir.join(name);
        if read_valid_managed_dir_marker(&path, name).is_none() {
            bail!(
                "refusing to remove unmanaged directory {}",
                path.display()
            );
        }
        remove_dir_all_writable(&path)?;
    }

    if !quiet {
        for name in &plan.conflict_non_symlinks {
            eprintln!(
                "agent-skills-catalog-reconcile: warning: skipping '{name}': \
                 unmanaged entry already exists at {}",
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

    let existing_entries = inspect_target_dir_entries(&opts.target)?;
    let plan = plan_reconcile_with_mode(
        opts.mode,
        &resolved,
        &deduped,
        &excluded,
        &existing_entries,
    );
    apply_plan(&opts.target, &plan, opts.mode, opts.quiet)?;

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
            install_mode: Some(opts.mode),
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
    let resolved_cat = resolve_catalog_with_hm(
        opts.catalog.as_deref(),
        opts.hm_catalog.as_deref(),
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
    if let Ok(resolved) =
        resolve_catalog_with_hm(None, opts.hm_catalog.as_deref(), manifest, false, true)
    {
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
            hm_catalog: opts.hm_catalog,
            target: opts.target,
            home_skills: opts.home_skills,
            local_overrides: opts.local_overrides,
            user_overrides: opts.user_overrides,
            mode: opts.mode,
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
