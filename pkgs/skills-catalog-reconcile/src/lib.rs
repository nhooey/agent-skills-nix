//! Pure functional core for reconciling repo-local `.agents/skills/` from
//! `.agents/skills.yaml` against a pre-built `catalog.json` (v1 schema).

pub mod audit;
pub mod ops;

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

use serde::{Deserialize, Serialize};
use thiserror::Error;

pub const DEFAULT_CATALOG_URL: &str = "github:nhooey/agent-skills-nixpkgs";
pub const STATE_FILE_NAME: &str = ".agent-skills-catalog-state.json";
pub const AUTO_FETCH_ENV_VAR: &str = "AGENT_SKILLS_AUTO_FETCH";
pub const INSTALL_MODE_ENV_VAR: &str = "AGENT_SKILLS_INSTALL_MODE";
pub const HM_CATALOG_ENV_VAR: &str = "AGENT_SKILLS_HM_CATALOG";
pub const MANAGED_DIR_MARKER: &str = ".agent-skills-catalog-managed.json";

#[derive(
    Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize, clap::ValueEnum,
)]
#[serde(rename_all = "lowercase")]
pub enum InstallMode {
    /// Create symlinks under `.agents/skills/<name>` pointing into the store.
    #[default]
    Symlink,
    /// Materialize managed, workspace-confined directory copies under `.agents/skills/<name>/`.
    Copy,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ManagedDirMarker {
    pub version: u64,
    pub skill: String,
    pub store_path: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ExistingEntry {
    /// Existing symlink with its link target path.
    Symlink(String),
    /// Existing managed directory carrying a valid marker with its source `store_path`.
    ManagedDir(String),
    /// Unmanaged file or directory (such as committed project skills or `.preferences.md`).
    Unmanaged,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SkillEntry {
    pub name: String,
    pub path: String,
    pub store_path: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Catalog {
    pub version: u64,
    pub catalog_url: Option<String>,
    pub rev: Option<String>,
    pub skills: BTreeMap<String, SkillEntry>,
    pub families: BTreeMap<String, Vec<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Manifest {
    pub catalog: String,
    pub rev: Option<String>,
    pub families: Vec<String>,
    pub extra: Vec<String>,
}

impl Default for Manifest {
    fn default() -> Self {
        Self {
            catalog: DEFAULT_CATALOG_URL.to_string(),
            rev: None,
            families: Vec::new(),
            extra: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Overrides {
    pub exclude: BTreeSet<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CatalogState {
    pub version: u64,
    pub catalog_url: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rev: Option<String>,
    pub catalog_store_path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub install_mode: Option<InstallMode>,
    pub skills: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DesiredLink {
    pub name: String,
    pub target: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReconcilePlan {
    pub create_or_update: Vec<DesiredLink>,
    pub remove_symlinks: Vec<String>,
    pub remove_managed_dirs: Vec<String>,
    pub skipped_dedup: Vec<String>,
    pub skipped_excluded: Vec<String>,
    pub conflict_non_symlinks: Vec<String>,
}

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum ValidationError {
    #[error("catalog.json: invalid JSON: {0}")]
    InvalidCatalogJson(String),
    #[error("catalog.json: unsupported catalog version {0} (expected 1)")]
    UnsupportedCatalogVersion(u64),
    #[error("catalog.json: {0}")]
    InvalidCatalog(String),
    #[error("skills.yaml: invalid manifest: {0}")]
    InvalidManifestYaml(String),
    #[error("skills.yaml: {0}")]
    InvalidManifest(String),
    #[error("overrides: invalid YAML: {0}")]
    InvalidOverridesYaml(String),
    #[error("overrides: {0}")]
    InvalidOverrides(String),
    #[error("invalid install mode '{0}' (expected 'symlink' or 'copy')")]
    InvalidInstallMode(String),
    #[error("unknown skill family(s): {unknown} (known families: {known})")]
    UnknownFamilies { unknown: String, known: String },
    #[error("unknown skill(s) in catalog: {0}")]
    UnknownSkills(String),
}

#[derive(Debug, Deserialize)]
struct RawSkillEntry {
    #[serde(default)]
    path: Option<String>,
    #[serde(rename = "storePath")]
    store_path: String,
}

#[derive(Debug, Deserialize)]
struct RawCatalog {
    version: u64,
    #[serde(default, alias = "catalogUrl")]
    catalog_url: Option<String>,
    #[serde(default)]
    rev: Option<String>,
    skills: BTreeMap<String, RawSkillEntry>,
    #[serde(default)]
    families: BTreeMap<String, Vec<String>>,
}

#[derive(Debug, Deserialize)]
#[serde(untagged)]
enum StringOrList {
    One(String),
    Many(Vec<String>),
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct RawManifest {
    #[serde(default)]
    catalog: Option<String>,
    #[serde(default)]
    rev: Option<String>,
    #[serde(default)]
    family: Option<StringOrList>,
    #[serde(default)]
    extra: Option<Vec<String>>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct RawOverrides {
    #[serde(default)]
    exclude: Option<Vec<String>>,
}

pub fn parse_catalog_str(input: &str) -> Result<Catalog, ValidationError> {
    let raw: RawCatalog = serde_json::from_str(input)
        .map_err(|e| ValidationError::InvalidCatalogJson(e.to_string()))?;

    if raw.version != 1 {
        return Err(ValidationError::UnsupportedCatalogVersion(raw.version));
    }

    let skills = raw
        .skills
        .into_iter()
        .map(|(name, entry)| {
            if name.is_empty() {
                return Err(ValidationError::InvalidCatalog(
                    "skill name must be a non-empty string".to_string(),
                ));
            }
            if matches!(name.as_str(), "." | ".." | STATE_FILE_NAME | MANAGED_DIR_MARKER)
                || name.contains('/')
                || name.contains('\\')
            {
                return Err(ValidationError::InvalidCatalog(format!(
                    "skill name '{name}' must be a single path segment and not a reserved metadata file"
                )));
            }
            if entry.store_path.is_empty() {
                return Err(ValidationError::InvalidCatalog(format!(
                    "skill '{name}' is missing a non-empty 'storePath'"
                )));
            }
            let path = entry.path.unwrap_or_else(|| format!("skills/{name}"));
            if path.is_empty() {
                return Err(ValidationError::InvalidCatalog(format!(
                    "skill '{name}' has empty 'path'"
                )));
            }
            Ok((
                name.clone(),
                SkillEntry {
                    name,
                    path,
                    store_path: entry.store_path,
                },
            ))
        })
        .collect::<Result<BTreeMap<_, _>, _>>()?;

    let families = raw
        .families
        .into_iter()
        .map(|(family, members)| {
            if family.is_empty() {
                return Err(ValidationError::InvalidCatalog(
                    "family name must be a non-empty string".to_string(),
                ));
            }
            if members.iter().any(|m| m.is_empty()) {
                return Err(ValidationError::InvalidCatalog(format!(
                    "family '{family}' contains an empty skill name"
                )));
            }
            Ok((family, members))
        })
        .collect::<Result<BTreeMap<_, _>, _>>()?;

    Ok(Catalog {
        version: 1,
        catalog_url: raw.catalog_url.filter(|s| !s.is_empty()),
        rev: raw.rev.filter(|s| !s.is_empty()),
        skills,
        families,
    })
}

/// Validates internal consistency of a parsed `Catalog` (every skill referenced
/// by any family must exist in `catalog.skills`).
pub fn validate_catalog(catalog: &Catalog) -> Result<(), ValidationError> {
    for (family, members) in &catalog.families {
        let missing: Vec<&str> = members
            .iter()
            .map(String::as_str)
            .filter(|name| !catalog.skills.contains_key(*name))
            .collect();
        if !missing.is_empty() {
            return Err(ValidationError::InvalidCatalog(format!(
                "family '{family}' references unknown skill(s): {}",
                missing.join(", ")
            )));
        }
    }
    Ok(())
}

pub fn parse_manifest_str(input: &str) -> Result<Manifest, ValidationError> {
    let raw: Option<RawManifest> = serde_yaml_ng::from_str(input)
        .map_err(|e| ValidationError::InvalidManifestYaml(e.to_string()))?;

    let Some(raw) = raw else {
        return Ok(Manifest::default());
    };

    let catalog = match raw.catalog {
        None => DEFAULT_CATALOG_URL.to_string(),
        Some(s) if s.is_empty() => {
            return Err(ValidationError::InvalidManifest(
                "'catalog' must not be empty".to_string(),
            ));
        }
        Some(s) => s,
    };

    let rev = match raw.rev {
        None => None,
        Some(s) if s.is_empty() => {
            return Err(ValidationError::InvalidManifest(
                "'rev' must not be empty".to_string(),
            ));
        }
        Some(s) => Some(s),
    };

    let families = match raw.family {
        None => Vec::new(),
        Some(StringOrList::One(s)) => {
            if s.is_empty() {
                return Err(ValidationError::InvalidManifest(
                    "'family' must not be empty".to_string(),
                ));
            }
            vec![s]
        }
        Some(StringOrList::Many(items)) => {
            if items.iter().any(|s| s.is_empty()) {
                return Err(ValidationError::InvalidManifest(
                    "'family' must not contain empty strings".to_string(),
                ));
            }
            items
        }
    };

    let extra = match raw.extra {
        None => Vec::new(),
        Some(items) => {
            if items.iter().any(|s| s.is_empty()) {
                return Err(ValidationError::InvalidManifest(
                    "'extra' must not contain empty strings".to_string(),
                ));
            }
            items
        }
    };

    Ok(Manifest {
        catalog,
        rev,
        families,
        extra,
    })
}

pub fn parse_overrides_str(input: &str) -> Result<Overrides, ValidationError> {
    let raw: Option<RawOverrides> = serde_yaml_ng::from_str(input)
        .map_err(|e| ValidationError::InvalidOverridesYaml(e.to_string()))?;

    let Some(raw) = raw else {
        return Ok(Overrides::default());
    };

    let exclude_list = raw.exclude.unwrap_or_default();
    if exclude_list.iter().any(|s| s.is_empty()) {
        return Err(ValidationError::InvalidOverrides(
            "'exclude' must not contain empty strings".to_string(),
        ));
    }

    Ok(Overrides {
        exclude: exclude_list.into_iter().collect(),
    })
}

pub fn merge_overrides(layers: &[Overrides]) -> BTreeSet<String> {
    layers
        .iter()
        .flat_map(|o| o.exclude.iter().cloned())
        .collect()
}

/// Resolves the effective install mode from CLI `--mode` and
/// `AGENT_SKILLS_INSTALL_MODE`. An explicit CLI flag overrides the environment
/// variable; both unset defaults to `InstallMode::Symlink`.
pub fn effective_install_mode(
    cli_mode: Option<InstallMode>,
    env_mode: Option<&str>,
) -> Result<InstallMode, ValidationError> {
    if let Some(mode) = cli_mode {
        return Ok(mode);
    }
    let Some(raw) = env_mode.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(InstallMode::Symlink);
    };
    match raw {
        "symlink" => Ok(InstallMode::Symlink),
        "copy" => Ok(InstallMode::Copy),
        other => Err(ValidationError::InvalidInstallMode(other.to_string())),
    }
}

/// Resolves an optional Tier-1 Home Manager catalog directory override from
/// CLI `--hm-catalog` and `AGENT_SKILLS_HM_CATALOG`.
pub fn effective_hm_catalog(
    cli_hm_catalog: Option<&Path>,
    env_hm_catalog: Option<&str>,
) -> Option<std::path::PathBuf> {
    if let Some(path) = cli_hm_catalog
        && !path.as_os_str().is_empty()
        && path.to_str().is_none_or(|s| !s.trim().is_empty())
    {
        return Some(path.to_path_buf());
    }
    env_hm_catalog
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from)
}

/// Parses and validates a `.agent-skills-catalog-managed.json` marker file.
pub fn parse_managed_dir_marker(input: &str) -> Option<ManagedDirMarker> {
    let marker: ManagedDirMarker = serde_json::from_str(input).ok()?;
    if marker.version != 1 || marker.skill.is_empty() || marker.store_path.is_empty() {
        return None;
    }
    Some(marker)
}

/// Computes owner-writable Unix permissions for copied store entries while
/// preserving executable bits on scripts.
pub fn normalized_copied_mode(src_mode: u32, is_dir: bool) -> u32 {
    if is_dir || (src_mode & 0o111) != 0 {
        0o755
    } else {
        0o644
    }
}

/// Resolves whether Tier 3 remote fetching is enabled from CLI flags and the
/// `AGENT_SKILLS_AUTO_FETCH` environment variable. Explicit `--no-fetch`
/// always wins over `AGENT_SKILLS_AUTO_FETCH=1`.
pub fn effective_fetch_enabled(
    fetch_flag: bool,
    no_fetch_flag: bool,
    auto_fetch_env: Option<&str>,
) -> bool {
    if no_fetch_flag {
        false
    } else if fetch_flag {
        true
    } else {
        auto_fetch_env == Some("1")
    }
}

/// Returns true when a validation error may come from a stale unpinned cached
/// catalog missing newly added skills or families, so one Tier 3 refresh retry
/// is warranted.
pub fn should_refresh_unpinned_cache(
    err: &ValidationError,
    manifest: &Manifest,
    from_cached_tier: bool,
    fetch_enabled: bool,
) -> bool {
    from_cached_tier
        && fetch_enabled
        && manifest.rev.is_none()
        && matches!(
            err,
            ValidationError::UnknownSkills(_) | ValidationError::UnknownFamilies { .. }
        )
}

/// Checks whether a local Tier 1 Home Manager catalog satisfies the manifest's
/// `catalog` URL and optional `rev`.
pub fn local_catalog_matches(catalog: &Catalog, manifest: &Manifest) -> bool {
    let url_ok = match &catalog.catalog_url {
        None => manifest.catalog == DEFAULT_CATALOG_URL,
        Some(url) => url == &manifest.catalog,
    };
    let rev_ok = match &manifest.rev {
        None => true,
        Some(req_rev) => catalog.rev.as_deref() == Some(req_rev.as_str()),
    };
    url_ok && rev_ok
}

/// Deterministic, filesystem-safe cache directory key for Tier 2/3 remote
/// catalogs under `$XDG_CACHE_HOME/agent-skills-catalog/<key>`.
pub fn cache_key_for(catalog_url: &str, rev: Option<&str>) -> String {
    let sanitize = |s: &str| -> String {
        s.chars()
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_' {
                    c
                } else {
                    '_'
                }
            })
            .collect()
    };
    let rev_part = rev.unwrap_or("latest");
    format!("{}@{}", sanitize(catalog_url), sanitize(rev_part))
}

/// Builds the Nix flake installable `<catalog>[/<rev>]#catalog` for Tier 3 fetch.
pub fn flake_ref_for(catalog_url: &str, rev: Option<&str>) -> String {
    match rev {
        None => format!("{catalog_url}#catalog"),
        Some(r) => {
            if catalog_url.starts_with("github:")
                || catalog_url.starts_with("gitlab:")
                || catalog_url.starts_with("sourcehut:")
            {
                format!("{}/{}#catalog", catalog_url.trim_end_matches('/'), r)
            } else if catalog_url.contains('?') {
                format!("{catalog_url}&rev={r}#catalog")
            } else {
                format!("{catalog_url}?rev={r}#catalog")
            }
        }
    }
}

pub fn resolve_skills<'a>(
    manifest: &Manifest,
    catalog: &'a Catalog,
) -> Result<Vec<&'a SkillEntry>, ValidationError> {
    let unknown_families: Vec<&str> = manifest
        .families
        .iter()
        .filter(|fam| !catalog.families.contains_key(fam.as_str()))
        .map(String::as_str)
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();

    if !unknown_families.is_empty() {
        let known = if catalog.families.is_empty() {
            "(none)".to_string()
        } else {
            catalog
                .families
                .keys()
                .map(String::as_str)
                .collect::<Vec<_>>()
                .join(", ")
        };
        return Err(ValidationError::UnknownFamilies {
            unknown: unknown_families.join(", "),
            known,
        });
    }

    let raw_names = manifest
        .families
        .iter()
        .flat_map(|fam| catalog.families[fam].iter().map(String::as_str))
        .chain(manifest.extra.iter().map(String::as_str));

    let mut seen = BTreeSet::new();
    let ordered_names: Vec<&str> = raw_names.filter(|name| seen.insert(*name)).collect();

    let unknown_skills: Vec<&str> = ordered_names
        .iter()
        .copied()
        .filter(|name| !catalog.skills.contains_key(*name))
        .collect();

    if !unknown_skills.is_empty() {
        return Err(ValidationError::UnknownSkills(unknown_skills.join(", ")));
    }

    Ok(ordered_names
        .into_iter()
        .map(|name| &catalog.skills[name])
        .collect())
}

pub fn is_deduped(
    entry: &SkillEntry,
    resolved_store_path: Option<&Path>,
    home_real_path: Option<&Path>,
    home_skill_md_bytes: Option<&[u8]>,
    store_skill_md_bytes: Option<&[u8]>,
) -> bool {
    if let Some(home_real) = home_real_path {
        if home_real == Path::new(&entry.store_path) {
            return true;
        }
        if let Some(store_real) = resolved_store_path
            && home_real == store_real
        {
            return true;
        }
    }

    if let (Some(home_bytes), Some(store_bytes)) = (home_skill_md_bytes, store_skill_md_bytes)
        && home_bytes == store_bytes
    {
        return true;
    }

    false
}

pub fn plan_reconcile_with_mode(
    mode: InstallMode,
    resolved: &[&SkillEntry],
    deduped_names: &BTreeSet<String>,
    excluded_names: &BTreeSet<String>,
    existing_entries: &BTreeMap<String, ExistingEntry>,
) -> ReconcilePlan {
    let active_entries: Vec<&SkillEntry> = resolved
        .iter()
        .copied()
        .filter(|entry| {
            !deduped_names.contains(&entry.name) && !excluded_names.contains(&entry.name)
        })
        .collect();

    let desired_names: BTreeSet<&str> = active_entries
        .iter()
        .map(|entry| entry.name.as_str())
        .collect();

    let conflict_non_symlinks: Vec<String> = active_entries
        .iter()
        .filter(|entry| matches!(existing_entries.get(&entry.name), Some(ExistingEntry::Unmanaged)))
        .map(|entry| entry.name.clone())
        .collect();

    let create_or_update: Vec<DesiredLink> = active_entries
        .iter()
        .filter(|entry| match (mode, existing_entries.get(&entry.name)) {
            (_, Some(ExistingEntry::Unmanaged)) => false,
            (InstallMode::Symlink, Some(ExistingEntry::Symlink(target))) => {
                target != &entry.store_path
            }
            (InstallMode::Copy, Some(ExistingEntry::ManagedDir(store_path))) => {
                store_path != &entry.store_path
            }
            _ => true,
        })
        .map(|entry| DesiredLink {
            name: entry.name.clone(),
            target: entry.store_path.clone(),
        })
        .collect();

    let remove_symlinks: Vec<String> = existing_entries
        .iter()
        .filter(|(name, kind)| {
            matches!(kind, ExistingEntry::Symlink(_)) && !desired_names.contains(name.as_str())
        })
        .map(|(name, _)| name.clone())
        .collect();

    let remove_managed_dirs: Vec<String> = existing_entries
        .iter()
        .filter(|(name, kind)| {
            matches!(kind, ExistingEntry::ManagedDir(_)) && !desired_names.contains(name.as_str())
        })
        .map(|(name, _)| name.clone())
        .collect();

    let skipped_dedup: Vec<String> = resolved
        .iter()
        .filter(|entry| {
            !excluded_names.contains(&entry.name) && deduped_names.contains(&entry.name)
        })
        .map(|entry| entry.name.clone())
        .collect();

    let skipped_excluded: Vec<String> = resolved
        .iter()
        .filter(|entry| excluded_names.contains(&entry.name))
        .map(|entry| entry.name.clone())
        .collect();

    ReconcilePlan {
        create_or_update,
        remove_symlinks,
        remove_managed_dirs,
        skipped_dedup,
        skipped_excluded,
        conflict_non_symlinks,
    }
}

pub fn plan_reconcile(
    resolved: &[&SkillEntry],
    deduped_names: &BTreeSet<String>,
    excluded_names: &BTreeSet<String>,
    existing_symlinks: &BTreeMap<String, String>,
    existing_non_symlinks: &BTreeSet<String>,
) -> ReconcilePlan {
    let mut existing: BTreeMap<String, ExistingEntry> = existing_symlinks
        .iter()
        .map(|(name, target)| (name.clone(), ExistingEntry::Symlink(target.clone())))
        .collect();
    for name in existing_non_symlinks {
        existing.insert(name.clone(), ExistingEntry::Unmanaged);
    }
    plan_reconcile_with_mode(
        InstallMode::Symlink,
        resolved,
        deduped_names,
        excluded_names,
        &existing,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_catalog() -> Catalog {
        parse_catalog_str(
            r#"{
              "version": 1,
              "catalog_url": "github:nhooey/agent-skills-nixpkgs",
              "rev": "abc1234",
              "skills": {
                "alpha": { "path": "skills/alpha", "storePath": "/nix/store/aaa-alpha" },
                "beta": { "path": "skills/beta", "storePath": "/nix/store/bbb-beta" },
                "gamma": { "path": "skills/gamma", "storePath": "/nix/store/ccc-gamma" }
              },
              "families": {
                "apps": ["alpha", "beta"],
                "nix": ["beta", "gamma"]
              }
            }"#,
        )
        .expect("valid sample catalog")
    }

    #[test]
    fn parses_empty_manifest_with_default_catalog() {
        let m = parse_manifest_str("").unwrap();
        assert_eq!(m.catalog, DEFAULT_CATALOG_URL);
        assert_eq!(m.rev, None);
        assert!(m.families.is_empty());
        assert!(m.extra.is_empty());
    }

    #[test]
    fn parses_catalog_rev_scalar_and_list_family() {
        let m1 = parse_manifest_str(
            "catalog: github:org/skills\nrev: deadbeef\nfamily: apps\nextra:\n  - gamma\n",
        )
        .unwrap();
        assert_eq!(m1.catalog, "github:org/skills");
        assert_eq!(m1.rev.as_deref(), Some("deadbeef"));
        assert_eq!(m1.families, vec!["apps"]);
        assert_eq!(m1.extra, vec!["gamma"]);

        let m2 = parse_manifest_str("family:\n  - apps\n  - nix\n").unwrap();
        assert_eq!(m2.catalog, DEFAULT_CATALOG_URL);
        assert_eq!(m2.rev, None);
        assert_eq!(m2.families, vec!["apps", "nix"]);
    }

    #[test]
    fn rejects_unknown_manifest_key() {
        let err = parse_manifest_str("familiy: apps\n").unwrap_err();
        assert!(err.to_string().contains("familiy"), "unexpected error: {err}");
    }

    #[test]
    fn local_catalog_matching_handles_url_and_rev() {
        let cat = sample_catalog();
        let floating = parse_manifest_str("family: apps\n").unwrap();
        assert!(local_catalog_matches(&cat, &floating));

        let pinned_same = parse_manifest_str("rev: abc1234\nfamily: apps\n").unwrap();
        assert!(local_catalog_matches(&cat, &pinned_same));

        let pinned_diff = parse_manifest_str("rev: fff9999\nfamily: apps\n").unwrap();
        assert!(!local_catalog_matches(&cat, &pinned_diff));

        let other_url = parse_manifest_str("catalog: github:other/catalog\n").unwrap();
        assert!(!local_catalog_matches(&cat, &other_url));
    }

    #[test]
    fn cache_key_and_flake_ref_are_deterministic() {
        assert_eq!(
            cache_key_for("github:nhooey/agent-skills-nixpkgs", None),
            "github_nhooey_agent-skills-nixpkgs@latest"
        );
        assert_eq!(
            cache_key_for("github:nhooey/agent-skills-nixpkgs", Some("abc1234")),
            "github_nhooey_agent-skills-nixpkgs@abc1234"
        );
        assert_eq!(
            flake_ref_for("github:nhooey/agent-skills-nixpkgs", None),
            "github:nhooey/agent-skills-nixpkgs#catalog"
        );
        assert_eq!(
            flake_ref_for("github:nhooey/agent-skills-nixpkgs", Some("abc1234")),
            "github:nhooey/agent-skills-nixpkgs/abc1234#catalog"
        );
    }

    #[test]
    fn parses_and_merges_exclude_overrides() {
        let local = parse_overrides_str("exclude:\n  - beta\n").unwrap();
        let user = parse_overrides_str("exclude:\n  - gamma\n  - beta\n").unwrap();
        let merged = merge_overrides(&[local, user]);
        assert_eq!(
            merged,
            BTreeSet::from(["beta".to_string(), "gamma".to_string()])
        );
    }

    #[test]
    fn validates_catalog_family_references() {
        let valid = sample_catalog();
        assert!(validate_catalog(&valid).is_ok());

        let invalid = parse_catalog_str(
            r#"{
              "version": 1,
              "skills": {
                "alpha": { "path": "skills/alpha", "storePath": "/nix/store/aaa-alpha" }
              },
              "families": {
                "broken": ["alpha", "ghost"]
              }
            }"#,
        )
        .unwrap();
        let err = validate_catalog(&invalid).unwrap_err();
        assert!(err.to_string().contains("ghost"), "unexpected error: {err}");
    }

    #[test]
    fn resolves_deduplicated_order_and_rejects_unknowns() {
        let cat = sample_catalog();
        let m = parse_manifest_str("family:\n  - apps\n  - nix\nextra:\n  - alpha\n").unwrap();
        let resolved = resolve_skills(&m, &cat).unwrap();
        let names: Vec<&str> = resolved.iter().map(|s| s.name.as_str()).collect();
        assert_eq!(names, vec!["alpha", "beta", "gamma"]);

        let bad_fam = parse_manifest_str("family: nope\n").unwrap();
        let err = resolve_skills(&bad_fam, &cat).unwrap_err();
        assert!(err.to_string().contains("unknown skill family(s): nope"));

        let bad_skill = parse_manifest_str("extra:\n  - nope\n").unwrap();
        let err = resolve_skills(&bad_skill, &cat).unwrap_err();
        assert!(err.to_string().contains("unknown skill(s) in catalog: nope"));
    }

    #[test]
    fn plans_create_update_sweep_excludes_and_conflicts() {
        let cat = sample_catalog();
        let resolved = vec![
            &cat.skills["alpha"],
            &cat.skills["beta"],
            &cat.skills["gamma"],
        ];
        let deduped = BTreeSet::from(["beta".to_string()]);
        let excluded = BTreeSet::from(["alpha".to_string()]);
        let existing_symlinks = BTreeMap::from([
            ("alpha".to_string(), "/nix/store/aaa-alpha".to_string()),
            ("stale".to_string(), "/nix/store/zzz-stale".to_string()),
        ]);
        let existing_non_symlinks = BTreeSet::from(["gamma".to_string()]);

        let plan = plan_reconcile(
            &resolved,
            &deduped,
            &excluded,
            &existing_symlinks,
            &existing_non_symlinks,
        );
        assert!(plan.create_or_update.is_empty());
        assert_eq!(plan.remove_symlinks, vec!["alpha", "stale"]);
        assert_eq!(plan.skipped_dedup, vec!["beta"]);
        assert_eq!(plan.skipped_excluded, vec!["alpha"]);
        assert_eq!(plan.conflict_non_symlinks, vec!["gamma"]);
    }

    #[test]
    fn resolves_effective_fetch_from_flags_and_env() {
        assert!(!effective_fetch_enabled(false, false, None));
        assert!(!effective_fetch_enabled(false, false, Some("0")));
        assert!(effective_fetch_enabled(false, false, Some("1")));
        assert!(effective_fetch_enabled(true, false, None));
        assert!(effective_fetch_enabled(true, false, Some("0")));
        assert!(!effective_fetch_enabled(false, true, Some("1")));
        assert!(!effective_fetch_enabled(true, true, Some("1")));
    }

    #[test]
    fn decides_unpinned_cache_refresh_only_for_unknown_skills_or_families() {
        let unpinned = parse_manifest_str("family: apps\n").unwrap();
        let pinned = parse_manifest_str("rev: abc1234\nfamily: apps\n").unwrap();
        let unknown_skill = ValidationError::UnknownSkills("new-skill".to_string());
        let unknown_family = ValidationError::UnknownFamilies {
            unknown: "new-fam".to_string(),
            known: "apps".to_string(),
        };
        let invalid_manifest = ValidationError::InvalidManifest("bad".to_string());

        assert!(should_refresh_unpinned_cache(
            &unknown_skill,
            &unpinned,
            true,
            true
        ));
        assert!(should_refresh_unpinned_cache(
            &unknown_family,
            &unpinned,
            true,
            true
        ));
        assert!(!should_refresh_unpinned_cache(
            &invalid_manifest,
            &unpinned,
            true,
            true
        ));
        assert!(!should_refresh_unpinned_cache(
            &unknown_skill,
            &pinned,
            true,
            true
        ));
        assert!(!should_refresh_unpinned_cache(
            &unknown_skill,
            &unpinned,
            false,
            true
        ));
        assert!(!should_refresh_unpinned_cache(
            &unknown_skill,
            &unpinned,
            true,
            false
        ));
    }

    #[test]
    fn resolves_effective_install_mode_and_hm_catalog() {
        assert_eq!(
            effective_install_mode(None, None).unwrap(),
            InstallMode::Symlink
        );
        assert_eq!(
            effective_install_mode(None, Some("  ")).unwrap(),
            InstallMode::Symlink
        );
        assert_eq!(
            effective_install_mode(None, Some("copy")).unwrap(),
            InstallMode::Copy
        );
        assert_eq!(
            effective_install_mode(Some(InstallMode::Symlink), Some("copy")).unwrap(),
            InstallMode::Symlink
        );
        assert_eq!(
            effective_install_mode(Some(InstallMode::Copy), Some("invalid")).unwrap(),
            InstallMode::Copy
        );
        assert!(matches!(
            effective_install_mode(None, Some("hardlink")),
            Err(ValidationError::InvalidInstallMode(ref m)) if m == "hardlink"
        ));

        assert_eq!(effective_hm_catalog(None, None), None);
        assert_eq!(effective_hm_catalog(None, Some("   ")), None);
        assert_eq!(effective_hm_catalog(Some(Path::new("")), None), None);
        assert_eq!(
            effective_hm_catalog(Some(Path::new("  ")), Some("/nix/store/cat")),
            Some(std::path::PathBuf::from("/nix/store/cat"))
        );
        assert_eq!(
            effective_hm_catalog(None, Some("/nix/store/cat")),
            Some(std::path::PathBuf::from("/nix/store/cat"))
        );
        assert_eq!(
            effective_hm_catalog(Some(Path::new("/cli/cat")), Some("/env/cat")),
            Some(std::path::PathBuf::from("/cli/cat"))
        );
    }

    #[test]
    fn rejects_invalid_and_reserved_catalog_skill_names() {
        for bad in [
            ".",
            "..",
            "a/b",
            "a\\b",
            STATE_FILE_NAME,
            MANAGED_DIR_MARKER,
        ] {
            let json = serde_json::json!({
                "version": 1,
                "skills": {
                    bad: { "path": "skills/bad", "storePath": "/nix/store/bad" }
                }
            })
            .to_string();
            let err = parse_catalog_str(&json).unwrap_err();
            assert!(
                matches!(err, ValidationError::InvalidCatalog(_)),
                "expected InvalidCatalog for '{bad}', got: {err:?}"
            );
        }
    }

    #[test]
    fn parses_managed_dir_marker_and_normalizes_copied_permissions() {
        let valid = r#"{"version":1,"skill":"alpha","store_path":"/nix/store/aaa-alpha"}"#;
        assert_eq!(
            parse_managed_dir_marker(valid),
            Some(ManagedDirMarker {
                version: 1,
                skill: "alpha".to_string(),
                store_path: "/nix/store/aaa-alpha".to_string(),
            })
        );
        assert_eq!(
            parse_managed_dir_marker(r#"{"version":2,"skill":"alpha","store_path":"/x"}"#),
            None
        );
        assert_eq!(
            parse_managed_dir_marker(r#"{"version":1,"skill":"","store_path":"/x"}"#),
            None
        );
        assert_eq!(parse_managed_dir_marker("not json"), None);

        assert_eq!(normalized_copied_mode(0o555, true), 0o755);
        assert_eq!(normalized_copied_mode(0o444, false), 0o644);
        assert_eq!(normalized_copied_mode(0o555, false), 0o755);
        assert_eq!(normalized_copied_mode(0o400, false), 0o644);
    }

    #[test]
    fn plans_copy_mode_upgrades_skips_sweeps_and_protects_unmanaged() {
        let cat = sample_catalog();
        let resolved = vec![
            &cat.skills["alpha"],
            &cat.skills["beta"],
            &cat.skills["gamma"],
        ];
        let existing = BTreeMap::from([
            // Already up-to-date managed dir: O(1) skip.
            (
                "alpha".to_string(),
                ExistingEntry::ManagedDir("/nix/store/aaa-alpha".to_string()),
            ),
            // Legacy symlink: must upgrade to copy.
            (
                "beta".to_string(),
                ExistingEntry::Symlink("/nix/store/bbb-beta".to_string()),
            ),
            // Unmanaged local directory: must be preserved and reported as conflict.
            ("gamma".to_string(), ExistingEntry::Unmanaged),
            // Stale managed dir: must be swept.
            (
                "stale-dir".to_string(),
                ExistingEntry::ManagedDir("/nix/store/zzz-old".to_string()),
            ),
            // Stale symlink: must be swept.
            (
                "stale-link".to_string(),
                ExistingEntry::Symlink("/nix/store/zzz-link".to_string()),
            ),
            // Unmanaged preferences file: never touched.
            (
                "alpha.preferences.md".to_string(),
                ExistingEntry::Unmanaged,
            ),
        ]);

        let plan = plan_reconcile_with_mode(
            InstallMode::Copy,
            &resolved,
            &BTreeSet::new(),
            &BTreeSet::new(),
            &existing,
        );
        assert_eq!(
            plan.create_or_update,
            vec![DesiredLink {
                name: "beta".to_string(),
                target: "/nix/store/bbb-beta".to_string(),
            }]
        );
        assert_eq!(plan.remove_symlinks, vec!["stale-link"]);
        assert_eq!(plan.remove_managed_dirs, vec!["stale-dir"]);
        assert_eq!(plan.conflict_non_symlinks, vec!["gamma"]);

        // Switching back to Symlink mode downgrades alpha's ManagedDir to Symlink and sweeps stale-dir.
        let downgrade = plan_reconcile_with_mode(
            InstallMode::Symlink,
            &resolved,
            &BTreeSet::new(),
            &BTreeSet::new(),
            &existing,
        );
        assert_eq!(
            downgrade.create_or_update,
            vec![DesiredLink {
                name: "alpha".to_string(),
                target: "/nix/store/aaa-alpha".to_string(),
            }]
        );
        assert_eq!(downgrade.remove_symlinks, vec!["stale-link"]);
        assert_eq!(downgrade.remove_managed_dirs, vec!["stale-dir"]);
        assert_eq!(downgrade.conflict_non_symlinks, vec!["gamma"]);
    }
}
