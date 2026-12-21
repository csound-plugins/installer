# Agent notes

## This repo is the source of truth for the Csound installers

`getcsound.sh` and `getcsound.ps1` here are the canonical scripts. Every other
copy is a generated mirror and must be kept byte-identical to these files:

- `~/dev/forks/csoundqt.github.io/docs/` (published site)

**Edit the scripts here, never in the mirrors.** `scripts/sync.sh` copies both
files to the mirrors and then deploys/pushes the site

`scripts/hooks/post-commit` runs `scripts/sync.sh` after a commit that changes
`getcsound.sh` or `getcsound.ps1`. Activate it with `scripts/install-hooks.sh`
(sets `core.hooksPath` to `scripts/hooks`).

## Authentication

The scripts resolve a GitHub API token from `CSOUND7_GH_TOKEN`, `GH_TOKEN` or
`GITHUB_TOKEN`, and fall back to `gh auth token`. CI passes the workflow token
via `GH_TOKEN` (see `.github/workflows/ci.yml`). Anonymous GitHub API requests
are rate-limited and commonly fail with HTTP 403 from shared runner IPs.

## Tests

Run `bash tests/lint.sh` (syntax, CLI smoke tests, token-auth regression tests).
