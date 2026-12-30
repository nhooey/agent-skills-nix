//! Contributor entrypoint for `nix run github:nhooey/agent-skills-nix#reconcile`.
//! Equivalent to `agent-skills-catalog-reconcile --fetch` with optional overrides.

use std::path::PathBuf;
use std::process::ExitCode;

use clap::Parser;

use agent_skills_catalog_reconcile::ops::{ReconcileOptions, run_reconcile};
use agent_skills_catalog_reconcile::{
    HM_CATALOG_ENV_VAR, INSTALL_MODE_ENV_VAR, InstallMode, effective_hm_catalog,
    effective_install_mode,
};

#[derive(Debug, Parser)]
#[command(
    name = "agent-skills-catalog-reconcile-fetch",
    about = "Fetch (if needed) and reconcile repo-local .agents/skills/ from .agents/skills.yaml."
)]
struct FetchCli {
    #[arg(long, default_value = ".agents/skills.yaml")]
    manifest: PathBuf,

    #[arg(long)]
    catalog: Option<PathBuf>,

    #[arg(long)]
    hm_catalog: Option<PathBuf>,

    #[arg(long, default_value = ".agents/skills")]
    target: PathBuf,

    #[arg(long, value_enum)]
    mode: Option<InstallMode>,

    #[arg(long)]
    home_skills: Option<PathBuf>,

    #[arg(long)]
    local_overrides: Option<PathBuf>,

    #[arg(long)]
    user_overrides: Option<PathBuf>,

    #[arg(long)]
    check: bool,

    #[arg(long, short = 'q')]
    quiet: bool,
}

fn main() -> ExitCode {
    let cli = FetchCli::parse();
    let env_install_mode = std::env::var(INSTALL_MODE_ENV_VAR).ok();
    let env_hm_catalog = std::env::var(HM_CATALOG_ENV_VAR).ok();

    let res = effective_install_mode(cli.mode, env_install_mode.as_deref())
        .map_err(anyhow::Error::from)
        .and_then(|resolved_mode| {
            let resolved_hm =
                effective_hm_catalog(cli.hm_catalog.as_deref(), env_hm_catalog.as_deref());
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
                fetch: true,
                no_fetch: false,
                quiet: cli.quiet,
            })
        });
    match res {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("agent-skills-catalog-reconcile: {err:#}");
            ExitCode::FAILURE
        }
    }
}
