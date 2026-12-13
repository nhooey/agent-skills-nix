//! Pure audit-before-apply catalog diffing, executable change detection, and
//! preference schema drift analysis.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;

use serde::Deserialize;
use similar::TextDiff;

use crate::Catalog;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SkillFile {
    pub bytes: Vec<u8>,
    pub mode: u32,
}

impl SkillFile {
    pub fn is_executable(&self) -> bool {
        (self.mode & 0o111) != 0
    }
}

pub type SkillTree = BTreeMap<String, SkillFile>;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PreferenceSchema {
    pub defaults: BTreeMap<String, String>,
    pub required: BTreeSet<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PreferenceDriftKind {
    MissingRequired { key: String },
    StaleRemoved { key: String },
    DefaultChanged { key: String, old: String, new: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PreferenceDrift {
    pub skill: String,
    pub kind: PreferenceDriftKind,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExecutableFlag {
    pub skill: String,
    pub rel_path: String,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileDiff {
    pub rel_path: String,
    pub unified_diff: String,
    pub is_executable_change: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SkillChange {
    pub name: String,
    pub old_store_path: String,
    pub new_store_path: String,
    pub file_diffs: Vec<FileDiff>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuditReport {
    pub catalog_url: Option<String>,
    pub old_rev: Option<String>,
    pub new_rev: Option<String>,
    pub compare_url: Option<String>,
    pub added_skills: Vec<String>,
    pub removed_skills: Vec<String>,
    pub changed_skills: Vec<SkillChange>,
    pub executable_flags: Vec<ExecutableFlag>,
    pub preference_drift: Vec<PreferenceDrift>,
}

#[derive(Debug, Deserialize)]
struct JsonPreferenceProperty {
    #[serde(default)]
    default: Option<serde_json::Value>,
}

#[derive(Debug, Deserialize)]
struct JsonPreferenceSchema {
    #[serde(default)]
    properties: BTreeMap<String, JsonPreferenceProperty>,
    #[serde(default)]
    required: Vec<String>,
}

/// Builds a GitHub compare URL when `catalog_url` is `github:<owner>/<repo>`
/// and both revisions are known.
pub fn github_compare_url(
    catalog_url: Option<&str>,
    old_rev: Option<&str>,
    new_rev: Option<&str>,
) -> Option<String> {
    let url = catalog_url?;
    let slug = url.strip_prefix("github:")?.trim_end_matches('/');
    let old_r = old_rev?;
    let new_r = new_rev?;
    if slug.is_empty() || old_r == new_r {
        return None;
    }
    Some(format!("https://github.com/{slug}/compare/{old_r}...{new_r}"))
}

/// Extracts preference keys and defaults from a skill tree:
/// 1. `preferences.schema.json` (JSON Schema `properties` + `required` + `default`)
/// 2. `SKILL.md` `## Your preferences` / `## Preferences` bullet lines (`- Key: value`).
pub fn extract_preference_schema(tree: &SkillTree) -> PreferenceSchema {
    let mut schema = PreferenceSchema::default();

    if let Some(file) = tree.get("preferences.schema.json")
        && let Ok(text) = std::str::from_utf8(&file.bytes)
        && let Ok(parsed) = serde_json::from_str::<JsonPreferenceSchema>(text)
    {
        for (key, prop) in parsed.properties {
            let default_str = prop
                .default
                .map(|v| match v {
                    serde_json::Value::String(s) => s,
                    other => other.to_string(),
                })
                .unwrap_or_default();
            schema.defaults.insert(key, default_str);
        }
        for req in parsed.required {
            schema.required.insert(req);
        }
        return schema;
    }

    if let Some(file) = tree.get("SKILL.md")
        && let Ok(text) = std::str::from_utf8(&file.bytes)
    {
        return parse_markdown_preferences_section(text);
    }

    schema
}

/// Extracts `- Key: value` entries from a `.preferences.md` file.
pub fn parse_user_preferences_md(text: &str) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    for line in text.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("- ")
            && let Some((k, v)) = rest.split_once(':')
        {
            let key = k.trim();
            if !key.is_empty() {
                out.insert(key.to_string(), v.trim().to_string());
            }
        }
    }
    out
}

fn parse_markdown_preferences_section(text: &str) -> PreferenceSchema {
    let mut schema = PreferenceSchema::default();
    let mut in_pref_section = false;
    let mut in_fence = false;

    for line in text.lines() {
        let trimmed = line.trim();
        if let Some(heading) = trimmed.strip_prefix("## ") {
            let lower = heading.trim().to_ascii_lowercase();
            in_pref_section = lower == "your preferences" || lower == "preferences";
            in_fence = false;
            continue;
        }
        if !in_pref_section {
            continue;
        }
        if trimmed.starts_with("```") {
            in_fence = !in_fence;
            continue;
        }
        if in_fence
            && let Some(rest) = trimmed.strip_prefix("- ")
            && let Some((k, v)) = rest.split_once(':')
        {
            let key = k.trim();
            if !key.is_empty() {
                schema
                    .defaults
                    .insert(key.to_string(), v.trim().to_string());
            }
        }
    }

    schema
}

fn diff_preference_schemas(
    skill: &str,
    old_schema: &PreferenceSchema,
    new_schema: &PreferenceSchema,
    user_prefs: Option<&BTreeMap<String, String>>,
) -> Vec<PreferenceDrift> {
    let mut drift = Vec::new();

    // Check required keys in new schema missing from old schema or user prefs.
    for req_key in &new_schema.required {
        let missing_in_old = !old_schema.defaults.contains_key(req_key)
            && !old_schema.required.contains(req_key);
        let missing_in_user = user_prefs.is_some_and(|u| !u.contains_key(req_key));
        if missing_in_old || missing_in_user {
            drift.push(PreferenceDrift {
                skill: skill.to_string(),
                kind: PreferenceDriftKind::MissingRequired {
                    key: req_key.clone(),
                },
            });
        }
    }

    // Check keys removed from schema (stale in old schema or user prefs).
    let mut stale_keys: BTreeSet<&str> = old_schema
        .defaults
        .keys()
        .map(String::as_str)
        .filter(|k| !new_schema.defaults.contains_key(*k) && !new_schema.required.contains(*k))
        .collect();

    if let Some(user) = user_prefs {
        for k in user.keys() {
            if !new_schema.defaults.is_empty()
                && !new_schema.defaults.contains_key(k)
                && !new_schema.required.contains(k)
            {
                stale_keys.insert(k.as_str());
            }
        }
    }

    for key in stale_keys {
        drift.push(PreferenceDrift {
            skill: skill.to_string(),
            kind: PreferenceDriftKind::StaleRemoved {
                key: key.to_string(),
            },
        });
    }

    // Check changed defaults.
    for (key, new_default) in &new_schema.defaults {
        if let Some(old_default) = old_schema.defaults.get(key)
            && old_default != new_default
        {
            drift.push(PreferenceDrift {
                skill: skill.to_string(),
                kind: PreferenceDriftKind::DefaultChanged {
                    key: key.clone(),
                    old: old_default.clone(),
                    new: new_default.clone(),
                },
            });
        }
    }

    drift
}

fn unified_file_diff(rel_path: &str, old_bytes: Option<&[u8]>, new_bytes: Option<&[u8]>) -> String {
    let old_text = old_bytes.map(|b| std::str::from_utf8(b));
    let new_text = new_bytes.map(|b| std::str::from_utf8(b));

    match (old_text, new_text) {
        (Some(Err(_)), _) | (_, Some(Err(_))) => {
            format!("--- a/{rel_path}\n+++ b/{rel_path}\n<binary file changed>\n")
        }
        (old_opt, new_opt) => {
            let old_s = old_opt.and_then(Result::ok).unwrap_or("");
            let new_s = new_opt.and_then(Result::ok).unwrap_or("");
            let diff = TextDiff::from_lines(old_s, new_s);
            diff.unified_diff()
                .context_radius(3)
                .header(&format!("a/{rel_path}"), &format!("b/{rel_path}"))
                .to_string()
        }
    }
}

pub fn diff_catalogs(
    old_cat: &Catalog,
    new_cat: &Catalog,
    old_trees: &BTreeMap<String, SkillTree>,
    new_trees: &BTreeMap<String, SkillTree>,
    user_prefs_by_skill: &BTreeMap<String, BTreeMap<String, String>>,
) -> AuditReport {
    let catalog_url = new_cat
        .catalog_url
        .clone()
        .or_else(|| old_cat.catalog_url.clone());
    let old_rev = old_cat.rev.clone();
    let new_rev = new_cat.rev.clone();
    let compare_url = github_compare_url(
        catalog_url.as_deref(),
        old_rev.as_deref(),
        new_rev.as_deref(),
    );

    let added_skills: Vec<String> = new_cat
        .skills
        .keys()
        .filter(|name| !old_cat.skills.contains_key(*name))
        .cloned()
        .collect();

    let removed_skills: Vec<String> = old_cat
        .skills
        .keys()
        .filter(|name| !new_cat.skills.contains_key(*name))
        .cloned()
        .collect();

    let mut executable_flags = Vec::new();
    let mut preference_drift = Vec::new();
    let mut changed_skills = Vec::new();

    // Flag any executable files in newly added skills.
    for skill in &added_skills {
        if let Some(tree) = new_trees.get(skill) {
            for (rel_path, file) in tree {
                if file.is_executable() {
                    executable_flags.push(ExecutableFlag {
                        skill: skill.clone(),
                        rel_path: rel_path.clone(),
                        reason: format!("new executable file (mode {:04o})", file.mode & 0o777),
                    });
                }
            }
            let new_schema = extract_preference_schema(tree);
            preference_drift.extend(diff_preference_schemas(
                skill,
                &PreferenceSchema::default(),
                &new_schema,
                user_prefs_by_skill.get(skill),
            ));
        }
    }

    let empty_tree = SkillTree::new();

    // Compare common skills.
    for (name, old_entry) in &old_cat.skills {
        let Some(new_entry) = new_cat.skills.get(name) else {
            continue;
        };
        let old_tree = old_trees.get(name).unwrap_or(&empty_tree);
        let new_tree = new_trees.get(name).unwrap_or(&empty_tree);

        let all_paths: BTreeSet<&str> = old_tree
            .keys()
            .chain(new_tree.keys())
            .map(String::as_str)
            .collect();

        let mut file_diffs = Vec::new();
        for rel_path in all_paths {
            let old_file = old_tree.get(rel_path);
            let new_file = new_tree.get(rel_path);
            match (old_file, new_file) {
                (Some(of), Some(nf)) if of == nf => continue,
                (None, Some(nf)) => {
                    let is_exec = nf.is_executable();
                    if is_exec {
                        executable_flags.push(ExecutableFlag {
                            skill: name.clone(),
                            rel_path: rel_path.to_string(),
                            reason: format!("new executable file (mode {:04o})", nf.mode & 0o777),
                        });
                    }
                    file_diffs.push(FileDiff {
                        rel_path: rel_path.to_string(),
                        unified_diff: unified_file_diff(rel_path, None, Some(&nf.bytes)),
                        is_executable_change: is_exec,
                    });
                }
                (Some(of), None) => {
                    file_diffs.push(FileDiff {
                        rel_path: rel_path.to_string(),
                        unified_diff: unified_file_diff(rel_path, Some(&of.bytes), None),
                        is_executable_change: false,
                    });
                }
                (Some(of), Some(nf)) => {
                    let is_exec = nf.is_executable();
                    if is_exec {
                        let reason = if !of.is_executable() {
                            format!(
                                "file became executable (mode {:04o} -> {:04o})",
                                of.mode & 0o777,
                                nf.mode & 0o777
                            )
                        } else {
                            format!("modified executable file (mode {:04o})", nf.mode & 0o777)
                        };
                        executable_flags.push(ExecutableFlag {
                            skill: name.clone(),
                            rel_path: rel_path.to_string(),
                            reason,
                        });
                    }
                    let udiff = if of.bytes != nf.bytes {
                        unified_file_diff(rel_path, Some(&of.bytes), Some(&nf.bytes))
                    } else {
                        format!(
                            "--- a/{rel_path}\n+++ b/{rel_path}\n# mode changed: {:04o} -> {:04o}\n",
                            of.mode & 0o777,
                            nf.mode & 0o777
                        )
                    };
                    file_diffs.push(FileDiff {
                        rel_path: rel_path.to_string(),
                        unified_diff: udiff,
                        is_executable_change: is_exec,
                    });
                }
                (None, None) => {}
            }
        }

        if old_entry.store_path != new_entry.store_path || !file_diffs.is_empty() {
            let old_schema = extract_preference_schema(old_tree);
            let new_schema = extract_preference_schema(new_tree);
            preference_drift.extend(diff_preference_schemas(
                name,
                &old_schema,
                &new_schema,
                user_prefs_by_skill.get(name),
            ));

            changed_skills.push(SkillChange {
                name: name.clone(),
                old_store_path: old_entry.store_path.clone(),
                new_store_path: new_entry.store_path.clone(),
                file_diffs,
            });
        }
    }

    AuditReport {
        catalog_url,
        old_rev,
        new_rev,
        compare_url,
        added_skills,
        removed_skills,
        changed_skills,
        executable_flags,
        preference_drift,
    }
}

pub fn format_report(report: &AuditReport) -> String {
    let mut out = String::new();
    writeln!(out, "=== Catalog Audit Diff ===").unwrap();

    if let Some(url) = &report.catalog_url {
        writeln!(out, "Catalog: {url}").unwrap();
    }
    match (&report.old_rev, &report.new_rev) {
        (Some(o), Some(n)) => writeln!(out, "Commit range: {o}..{n}").unwrap(),
        (None, Some(n)) => writeln!(out, "Target rev: {n}").unwrap(),
        (Some(o), None) => writeln!(out, "Previous rev: {o}").unwrap(),
        (None, None) => {}
    }
    if let Some(cmp) = &report.compare_url {
        writeln!(out, "Compare: {cmp}").unwrap();
    }

    writeln!(
        out,
        "Summary: +{} added, -{} removed, ~{} changed",
        report.added_skills.len(),
        report.removed_skills.len(),
        report.changed_skills.len()
    )
    .unwrap();

    if !report.added_skills.is_empty() {
        writeln!(out, "\nAdded skills:").unwrap();
        for s in &report.added_skills {
            writeln!(out, "  + {s}").unwrap();
        }
    }

    if !report.removed_skills.is_empty() {
        writeln!(out, "\nRemoved skills:").unwrap();
        for s in &report.removed_skills {
            writeln!(out, "  - {s}").unwrap();
        }
    }

    if !report.executable_flags.is_empty() {
        writeln!(out, "\nWARNING: Executable file changes detected:").unwrap();
        for flag in &report.executable_flags {
            writeln!(out, "  [EXEC] {}/{}: {}", flag.skill, flag.rel_path, flag.reason).unwrap();
        }
    }

    if !report.preference_drift.is_empty() {
        writeln!(out, "\nWARNING: Preference schema drift detected:").unwrap();
        for item in &report.preference_drift {
            match &item.kind {
                PreferenceDriftKind::MissingRequired { key } => {
                    writeln!(out, "  [PREF] {}: missing required key '{key}'", item.skill).unwrap();
                }
                PreferenceDriftKind::StaleRemoved { key } => {
                    writeln!(out, "  [PREF] {}: stale/removed key '{key}'", item.skill).unwrap();
                }
                PreferenceDriftKind::DefaultChanged { key, old, new } => {
                    writeln!(
                        out,
                        "  [PREF] {}: default changed for '{key}': '{old}' -> '{new}'",
                        item.skill
                    )
                    .unwrap();
                }
            }
        }
    }

    if !report.changed_skills.is_empty() {
        writeln!(out, "\nChanged skills:").unwrap();
        for sc in &report.changed_skills {
            writeln!(out, "\n--- skill: {} ---", sc.name).unwrap();
            for fd in &sc.file_diffs {
                if fd.is_executable_change {
                    writeln!(out, "[EXEC] {}", fd.rel_path).unwrap();
                }
                out.push_str(&fd.unified_diff);
                if !fd.unified_diff.ends_with('\n') {
                    out.push('\n');
                }
            }
        }
    }

    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::parse_catalog_str;

    #[test]
    fn builds_github_compare_url() {
        assert_eq!(
            github_compare_url(
                Some("github:nhooey/agent-skills-nixpkgs"),
                Some("aaaa111"),
                Some("bbbb222"),
            )
            .as_deref(),
            Some("https://github.com/nhooey/agent-skills-nixpkgs/compare/aaaa111...bbbb222")
        );
        assert_eq!(
            github_compare_url(
                Some("github:nhooey/agent-skills-nixpkgs"),
                Some("aaaa111"),
                Some("aaaa111"),
            ),
            None
        );
    }

    #[test]
    fn detects_exec_changes_unified_diff_and_preference_drift() {
        let old_cat = parse_catalog_str(
            r#"{
              "version": 1,
              "catalog_url": "github:nhooey/agent-skills-nixpkgs",
              "rev": "1111111",
              "skills": {
                "alpha": { "path": "skills/alpha", "storePath": "/nix/store/old-alpha" },
                "removed-skill": { "path": "skills/removed-skill", "storePath": "/nix/store/old-rem" }
              },
              "families": { "apps": ["alpha"] }
            }"#,
        )
        .unwrap();
        let new_cat = parse_catalog_str(
            r#"{
              "version": 1,
              "catalog_url": "github:nhooey/agent-skills-nixpkgs",
              "rev": "2222222",
              "skills": {
                "alpha": { "path": "skills/alpha", "storePath": "/nix/store/new-alpha" },
                "added-skill": { "path": "skills/added-skill", "storePath": "/nix/store/new-add" }
              },
              "families": { "apps": ["alpha", "added-skill"] }
            }"#,
        )
        .unwrap();

        let old_trees = BTreeMap::from([(
            "alpha".to_string(),
            BTreeMap::from([
                (
                    "SKILL.md".to_string(),
                    SkillFile {
                        bytes: b"old line\n## Your preferences\n```markdown\n- Tier: 1\n- OldKey: yes\n```\n".to_vec(),
                        mode: 0o644,
                    },
                ),
            ]),
        )]);
        let new_trees = BTreeMap::from([
            (
                "alpha".to_string(),
                BTreeMap::from([
                    (
                        "SKILL.md".to_string(),
                        SkillFile {
                            bytes: b"new line\n## Your preferences\n```markdown\n- Tier: 2\n```\n".to_vec(),
                            mode: 0o644,
                        },
                    ),
                    (
                        "scripts/run.sh".to_string(),
                        SkillFile {
                            bytes: b"#!/bin/sh\necho hi\n".to_vec(),
                            mode: 0o755,
                        },
                    ),
                ]),
            ),
            (
                "added-skill".to_string(),
                BTreeMap::from([(
                    "preferences.schema.json".to_string(),
                    SkillFile {
                        bytes: br#"{"properties":{"mode":{"default":"fast"}},"required":["token"]}"#.to_vec(),
                        mode: 0o644,
                    },
                )]),
            ),
        ]);

        let report = diff_catalogs(&old_cat, &new_cat, &old_trees, &new_trees, &BTreeMap::new());
        assert_eq!(report.added_skills, vec!["added-skill"]);
        assert_eq!(report.removed_skills, vec!["removed-skill"]);
        assert_eq!(report.changed_skills.len(), 1);
        assert_eq!(report.executable_flags.len(), 1);
        assert_eq!(report.executable_flags[0].rel_path, "scripts/run.sh");

        let rendered = format_report(&report);
        assert!(rendered.contains("Commit range: 1111111..2222222"));
        assert!(rendered.contains("https://github.com/nhooey/agent-skills-nixpkgs/compare/1111111...2222222"));
        assert!(rendered.contains("[EXEC] alpha/scripts/run.sh"));
        assert!(rendered.contains("stale/removed key 'OldKey'"));
        assert!(rendered.contains("default changed for 'Tier': '1' -> '2'"));
        assert!(rendered.contains("missing required key 'token'"));
        assert!(rendered.contains("-old line"));
        assert!(rendered.contains("+new line"));
    }
}
