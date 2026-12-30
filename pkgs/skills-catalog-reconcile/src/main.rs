//! CLI entrypoint for `agent-skills-catalog-reconcile`.

use std::path::PathBuf;
use std::process::ExitCode;

use clap::{Parser, Subcommand};

use agent_skills_catalog_reconcile::ops::{
    ReconcileOptions, UpdateOptions, run_diff, run_reconcile, run_update, verify_catalog,
};
use agent_skills_catalog_reconcile::{
    AUTO_FETCH_ENV_VAR, HM_CATALOG_ENV_VAR, INSTALL_MODE_ENV_VAR, InstallMode,
    effective_fetch_enabled, effective_hm_catalog, effective_install_mode,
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

    /// Explicit path to catalog directory or catalog.json (bypasses 3-tier resolution).
    #[arg(long)]
    catalog: Option<PathBuf>,

    /// Override Tier-1 local Home Manager catalog directory (still honors manifest URL/rev matching;
    /// falls back to AGENT_SKILLS_HM_CATALOG and $XDG_DATA_HOME/agent-skills-catalog).
    #[arg(long)]
    hm_catalog: Option<PathBuf>,

    /// Target directory for repo-local skill entries.
    #[arg(long, default_value = ".agents/skills")]
    target: PathBuf,

    /// Install mode for reconciled skills (overrides AGENT_SKILLS_INSTALL_MODE; default: symlink).
    #[arg(long, value_enum)]
    mode: Option<InstallMode>,

    /// User-level skills directory used for single-level deduplication.
    #[arg(long)]
    home_skills: Option<PathBuf>,

    /// Repo-local overrides YAML path (default: .agents/skills.local.yaml).
    #[arg(long)]
    local_overrides: Option<PathBuf>,

    /// User-level overrides YAML path (default: $XDG_CONFIG_HOME/agent-skills-nix/overrides.yaml).
    #[arg(long)]
    user_overrides: Option<PathBuf>,

    /// Validate manifest against catalog.json without mutating target directory.
    #[arg(long)]
    check: bool,

    /// Allow Tier 3 remote fetch via `nix build` if no local or cached catalog matches.
    #[arg(long, conflicts_with = "no_fetch")]
    fetch: bool,

    /// Never hit the network or run `nix build` (strictly offline Tier 1 / Tier 2 only).
    #[arg(long)]
    no_fetch: bool,

    /// Suppress non-error warnings and informational messages.
    #[arg(long, short = 'q')]
    quiet: bool,
}

#[derive(Debug, Subcommand)]
enum Commands {
    /// Validate a pre-built skill catalog directory or catalog.json against v1 schema.
    VerifyCatalog {
        /// Path to the catalog derivation directory or catalog.json.
        path: PathBuf,
    },

    /// Audit-diff two catalog directories (or catalog.json files).
    Diff {
        /// Path to the old (active) catalog.
        old: PathBuf,
        /// Path to the new (candidate) catalog.
        new: PathBuf,
        /// Optional repo-local .agents/skills directory for checking user .preferences.md files.
        #[arg(long)]
        target: Option<PathBuf>,
    },

    /// Audit and optionally apply a catalog update (defaults to --dry-run).
    Update {
        /// Build and audit the candidate catalog without swapping the active symlink (default).
        #[arg(long, conflicts_with = "apply")]
        dry_run: bool,

        /// Apply the candidate catalog update after auditing.
        #[arg(long)]
        apply: bool,

        /// Path to repo-local skills manifest.
        #[arg(long, default_value = ".agents/skills.yaml")]
        manifest: PathBuf,

        /// Target directory for repo-local skill entries.
        #[arg(long, default_value = ".agents/skills")]
        target: PathBuf,

        /// Override Tier-1 local Home Manager catalog directory.
        #[arg(long)]
        hm_catalog: Option<PathBuf>,

        /// Install mode for reconciled skills (overrides AGENT_SKILLS_INSTALL_MODE; default: symlink).
        #[arg(long, value_enum)]
        mode: Option<InstallMode>,

        /// User-level skills directory used for single-level deduplication.
        #[arg(long)]
        home_skills: Option<PathBuf>,

        /// Repo-local overrides YAML path.
        #[arg(long)]
        local_overrides: Option<PathBuf>,

        /// User-level overrides YAML path.
        #[arg(long)]
        user_overrides: Option<PathBuf>,

        /// Override current catalog path for diffing.
        #[arg(long)]
        current: Option<PathBuf>,

        /// Pre-built candidate catalog path (skips `nix build` when provided).
        #[arg(long)]
        candidate: Option<PathBuf>,

        /// Target revision to build/update to.
        #[arg(long)]
        rev: Option<String>,

        /// Suppress non-error warnings.
        #[arg(long, short = 'q')]
        quiet: bool,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let env_install_mode = std::env::var(INSTALL_MODE_ENV_VAR).ok();
    let env_hm_catalog = std::env::var(HM_CATALOG_ENV_VAR).ok();

    let result = match cli.command {
        Some(Commands::VerifyCatalog { path }) => verify_catalog(&path),
        Some(Commands::Diff { old, new, target }) => {
            run_diff(&old, &new, target.as_deref()).map(|out| print!("{out}"))
        }
        Some(Commands::Update {
            dry_run: _,
            apply,
            manifest,
            target,
            hm_catalog,
            mode,
            home_skills,
            local_overrides,
            user_overrides,
            current,
            candidate,
            rev,
            quiet,
        }) => effective_install_mode(mode, env_install_mode.as_deref())
            .map_err(anyhow::Error::from)
            .and_then(|resolved_mode| {
                let resolved_hm =
                    effective_hm_catalog(hm_catalog.as_deref(), env_hm_catalog.as_deref());
                run_update(UpdateOptions {
                    manifest,
                    hm_catalog: resolved_hm,
                    target,
                    home_skills,
                    local_overrides,
                    user_overrides,
                    current,
                    candidate,
                    rev,
                    mode: resolved_mode,
                    apply,
                    quiet,
                })
            })
            .map(|out| print!("{out}")),
        None => {
            let env_auto_fetch = std::env::var(AUTO_FETCH_ENV_VAR).ok();
            let fetch = effective_fetch_enabled(cli.fetch, cli.no_fetch, env_auto_fetch.as_deref());
            effective_install_mode(cli.mode, env_install_mode.as_deref())
                .map_err(anyhow::Error::from)
                .and_then(|resolved_mode| {
                    let resolved_hm = effective_hm_catalog(
                        cli.hm_catalog.as_deref(),
                        env_hm_catalog.as_deref(),
                    );
                    run_reconcile(ReconcileOptions {
                        manifest: cli.manifest,
                        catalog: cli.catalog,
                        hm_catalog: resolved_hm,
                        target: cli.target,
                        home_skills: cli.home_skills,
                        local_overrides: cli.local_overrides,
                        user_overrides: cli.user_overrides,
                        mode: resolved_mode,
                        check: cli.check,
                        fetch,
                        no_fetch: cli.no_fetch,
                        quiet: cli.quiet,
                    })
                })
        }
    };

    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("agent-skills-catalog-reconcile: {err:#}");
            ExitCode::FAILURE
        }
    }
}
