//! Pure functional core for reconciling repo-local `.agents/skills/` from
//! `.agents/skills.yaml` against a pre-built `catalog.json` (v1 schema).

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

use serde::Deserialize;
use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SkillEntry {
    pub name: String,
    pub path: String,
    pub store_path: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Catalog {
    pub version: u64,
    pub skills: BTreeMap<String, SkillEntry>,
    pub families: BTreeMap<String, Vec<String>>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Manifest {
    pub families: Vec<String>,
    pub extra: Vec<String>,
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
    pub skipped_dedup: Vec<String>,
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
    family: Option<StringOrList>,
    #[serde(default)]
    extra: Option<Vec<String>>,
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

    Ok(Manifest { families, extra })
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

pub fn plan_reconcile(
    resolved: &[&SkillEntry],
    deduped_names: &BTreeSet<String>,
    existing_symlinks: &BTreeMap<String, String>,
    existing_non_symlinks: &BTreeSet<String>,
) -> ReconcilePlan {
    let active_entries: Vec<&SkillEntry> = resolved
        .iter()
        .copied()
        .filter(|entry| !deduped_names.contains(&entry.name))
        .collect();

    let desired_names: BTreeSet<&str> = active_entries
        .iter()
        .map(|entry| entry.name.as_str())
        .collect();

    let conflict_non_symlinks: Vec<String> = active_entries
        .iter()
        .filter(|entry| existing_non_symlinks.contains(&entry.name))
        .map(|entry| entry.name.clone())
        .collect();

    let create_or_update: Vec<DesiredLink> = active_entries
        .iter()
        .filter(|entry| {
            !existing_non_symlinks.contains(&entry.name)
                && existing_symlinks.get(&entry.name).map(String::as_str)
                    != Some(entry.store_path.as_str())
        })
        .map(|entry| DesiredLink {
            name: entry.name.clone(),
            target: entry.store_path.clone(),
        })
        .collect();

    let remove_symlinks: Vec<String> = existing_symlinks
        .keys()
        .filter(|name| !desired_names.contains(name.as_str()))
        .cloned()
        .collect();

    let skipped_dedup: Vec<String> = resolved
        .iter()
        .filter(|entry| deduped_names.contains(&entry.name))
        .map(|entry| entry.name.clone())
        .collect();

    ReconcilePlan {
        create_or_update,
        remove_symlinks,
        skipped_dedup,
        conflict_non_symlinks,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_catalog() -> Catalog {
        parse_catalog_str(
            r#"{
              "version": 1,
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
    fn parses_empty_manifest_as_default() {
        assert_eq!(parse_manifest_str("").unwrap(), Manifest::default());
        assert_eq!(
            parse_manifest_str("# just a comment\n").unwrap(),
            Manifest::default()
        );
    }

    #[test]
    fn parses_scalar_and_list_family() {
        let m1 = parse_manifest_str("family: apps\nextra:\n  - gamma\n").unwrap();
        assert_eq!(m1.families, vec!["apps"]);
        assert_eq!(m1.extra, vec!["gamma"]);

        let m2 = parse_manifest_str("family:\n  - apps\n  - nix\n").unwrap();
        assert_eq!(m2.families, vec!["apps", "nix"]);
        assert!(m2.extra.is_empty());
    }

    #[test]
    fn rejects_unknown_manifest_key() {
        let err = parse_manifest_str("familiy: apps\n").unwrap_err();
        assert!(err.to_string().contains("familiy"), "unexpected error: {err}");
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
        assert!(
            err.to_string().contains("ghost"),
            "unexpected error: {err}"
        );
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
    fn dedup_matches_store_path_or_skill_md_bytes() {
        let cat = sample_catalog();
        let alpha = &cat.skills["alpha"];
        assert!(is_deduped(
            alpha,
            Some(Path::new("/nix/store/aaa-alpha")),
            Some(Path::new("/nix/store/aaa-alpha")),
            None,
            None,
        ));
        assert!(is_deduped(
            alpha,
            Some(Path::new("/nix/store/aaa-alpha")),
            Some(Path::new("/other/path")),
            Some(b"same content"),
            Some(b"same content"),
        ));
        assert!(!is_deduped(
            alpha,
            Some(Path::new("/nix/store/aaa-alpha")),
            Some(Path::new("/other/path")),
            Some(b"different"),
            Some(b"same content"),
        ));
    }

    #[test]
    fn plans_create_update_sweep_and_conflicts() {
        let cat = sample_catalog();
        let resolved = vec![&cat.skills["alpha"], &cat.skills["beta"], &cat.skills["gamma"]];
        let deduped = BTreeSet::from(["beta".to_string()]);
        let existing_symlinks = BTreeMap::from([
            ("alpha".to_string(), "/nix/store/aaa-alpha".to_string()),
            ("stale".to_string(), "/nix/store/zzz-stale".to_string()),
        ]);
        let existing_non_symlinks = BTreeSet::from(["gamma".to_string()]);

        let plan = plan_reconcile(
            &resolved,
            &deduped,
            &existing_symlinks,
            &existing_non_symlinks,
        );
        assert!(plan.create_or_update.is_empty());
        assert_eq!(plan.remove_symlinks, vec!["stale"]);
        assert_eq!(plan.skipped_dedup, vec!["beta"]);
        assert_eq!(plan.conflict_non_symlinks, vec!["gamma"]);
    }
}
