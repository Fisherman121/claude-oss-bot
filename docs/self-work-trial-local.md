# Local model trial

- `tests/check.ps1` — runs every check a change to this project must pass: PowerShell parse of all `.ps1` files, JSON
  validity of `config.json` / `local-coder-settings.json` / `dashboard/package.json`, a call of `tests/unit.ps1` whose
  output is scanned for `FAIL`, `node --check` on `dashboard/server.js`, and a `vite build` of the dashboard (skipped
  with `-SkipBuild`, which skips the build but still runs the node syntax check). Exits 1 when anything failed.
- `tests/unit.ps1` — loads the bot's helper functions from `run.ps1` (its main body never runs) into a throwaway
  fixture folder, stubs the network-dependent helpers, and asserts the core logic: pacing blocks, the beta sampler and
  category weights, the Claude plan limit, coder order, the agy daily budget, the pre-review size/lockfile gate, the
  located-code context, issue risk scoring, repo fail penalties, AI policy bans, PEP 735 dependency groups, issue tokens,
  atomic writes, follow-up reply formatting, and template expansion. Exits with the number of failures.