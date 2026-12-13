//! Contributor entrypoint for `nix run github:nhooey/agent-skills-nix#reconcile`.
//! Equivalent to `agent-skills-catalog-reconcile --fetch` with optional overrides.

use std::path::PathBuf;
use std::process::ExitCode;

use clap::Parser;

use agent_skills_catalog_reconcile::ops::{ReconcileOptions, run_reconcile};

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

    #[arg(long, default_value = ".agents/skills")]
    target: PathBuf,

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
    let res = run_reconcile(ReconcileOptions {
        manifest: cli.manifest,
        catalog: cli.catalog,
        target: cli.target,
        home_skills: cli.home_skills,
        local_overrides: cli.local_overrides,
        user_overrides: cli.user_overrides,
        check: cli.check,
        fetch: true,
        no_fetch: false,
        quiet: cli.quiet,
    });
    match res {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("agent-skills-catalog-reconcile: {err:#}");
            ExitCode::FAILURE
        }
    }
}
