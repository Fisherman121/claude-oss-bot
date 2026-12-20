# Claude OSS contribution bot â€” runbook

At most **one** pull request per 2-hour IST window, to a vetted open-source project, fully unattended.
Windows (IST): 19:00â€“00:00, 00:00â€“05:00, 05:00â€“10:00, 10:00â€“15:00, 15:00â€“19:00 (the last is 4 h, as specified).

## How a run works (`run.ps1`)
1. **Lock + window gate** â€” single instance (named mutex). Exits at once, at no token cost, if this window
   already has a PR, was already handled, or had 2 errors. Missed windows are never caught up.
2. **Refresh own PRs** â€” merged/closed status; a repo that closes a bot PR unmerged is never targeted again.
3. **Follow-up first** â€” if a maintainer has commented or reviewed an open bot PR since the last push/reply,
   this window is spent answering it (fix + push, answer, or politely withdraw). Max 3 rounds per PR.
4. **Cap** â€” no new PR while 5 bot PRs are open (`maxOpenBotPRs`); at most one open bot PR per repo.
5. **Discovery (no LLM tokens)** â€” `gh search repos`: Python, â‰¥500 stars, licence, not fork/archived, pushed in
   the last 60 days, with good-first-issue / help-wanted issues; random order. Each repo needs a CONTRIBUTING
   file; any AI-restricting wording in CONTRIBUTING / AI_POLICY / CODE_OF_CONDUCT excludes it. Issues must be
   unassigned, 3â€“365 days old, â‰¤6 comments, not attempted before, and have no open/merged linked PR (GraphQL timeline).
6. **Local triage (Ollama, no Anthropic tokens)** â€” local model rates clarity/size/needs-decision; top 5 (max 2 per repo) go to Claude.
7. **Local coder (free)** â€” the script forks, clones and branches; then `mimo-v2.6:9b` (fallback `gemma4:12b`) runs inside
   the Claude Code harness pointed at Ollama (`--bare`, `ANTHROPIC_BASE_URL=http://localhost:11434`), sets up a venv,
   fixes the issue, runs tests and commits. Up to 2 candidates. It cannot push or use `gh`.
8. **Claude reviewer** â€” only if the local model produced a tested commit: re-checks claims/linked PRs/AI policy,
   reviews the diff strictly, may make small fixes, pushes to the fork and writes `result.json`, or rejects.
   Claude sessions load only project/local settings (no user plugins), ~31% less context per turn.
   `claudeFallback: true` in config lets Claude code from scratch when the local model fails (off by default).
9. **Deterministic validation** â€” candidate came from the vetted list, tests passed, diff â‰¤400 lines / â‰¤10 files,
   branch is on the fork, no linked PR appeared meanwhile, still no PR this window. Only then `gh pr create`.
   Every PR body ends with an AI-assistance disclosure.

## Files
| Path | Purpose |
|---|---|
| `config.json` | All thresholds, model choices, budget (`claudeMaxBudgetUsd` per session) |
| `PROMPT.md`, `FOLLOWUP.md` | Master prompts for new PRs and for review follow-ups |
| `state.json` | Windows handled, PRs made, attempted issues, blocked repos (idempotency/resume) |
| `logs/bot.log` | One line per step, incl. Claude token usage and cost per session |
| `runs/<timestamp>/` | Candidates, prompt, Claude JSON output, result, PR body for each run |
| `ask-local.ps1` | Local-model helper Claude can call to summarise large text |
| `local-coder-settings.json` | Settings for local-model sessions (points them at Ollama) |

## Speed-ups (added 2026-12-19)
- **Repo cache** `repo-cache.json`: CONTRIBUTING / AI-policy verdicts reused for `repoCacheHours` (24 h).
- **Prefetch** task `ClaudeOssBotPrefetch` runs `run.ps1 -Prefetch` at :35 every hour and writes `queue.json`;
  the next run uses it if younger than `queueMaxAgeMinutes` (75), re-checking linked PRs and attempts first.
- **Languages**: Python, JavaScript, TypeScript, Go, Rust, Java, Kotlin, C#, Ruby, PHP (`languages`).
  Toolchains installed by `setup-stacks.ps1` (log: `logs\setup-stacks.log`; safe to re-run). Each language gets its
  own setup/test instructions (`Get-SetupText` in run.ps1). Proactive linter mode stays Python-only.
- **Retry on failing tests** (`coderRetry`): if a coder commits but tests fail, the bot re-runs the coder's own test
  command (plain test runners only) and gives the same model one retry with the failure output.

## Making the local coder (mimo) more effective (added 2026-12-20)
Why: Gemini's weekly quota is the scarce resource, and in production mimo failed 2 of 2 issues that day with its edits
still **uncommitted** (turn cap / timeout), after which the bot reset the tree and paid Gemini to start over.
- **No-commit retry** (`coderRetry`, `coderRetryMinutes` 6, `coderRetryMaxTurns` 25): if a local coder ends with no commit, it gets
  one short second run, capped by `localBudgetMinutes`. Edits in the tree -> "salvage" (review your diff, run the tests, commit);
  clean tree -> "nudge" (first edit within 5 calls, or ok=false). Logged as `ev=coder_retry` in the ledger. Applies to the local
  model only, never to `agy:`.
- **Located code** (`Get-LocatedContext`): before the coder starts, the bot adds numbered code windows to the PLANNER NOTES: the
  planner's files plus the files that mention the issue's identifiers or are named after them (source first, then tests, never docs;
  ~20k chars). Deterministic, no LLM, about 0.5 s.
- **Prompt rules** in `LOCAL_CODER.md`: edit within ~10 calls, Edit not whole-file rewrites, no scratch/docs files, commit as soon as the test passes.
- Before a fallback coder starts, untracked files left by the first one are removed (`git clean`, keeping `.venv`/`node_modules`).
- **Measuring**: `bench\replay.ps1 -Run -Prod -Tag <name> -Models mimo-v2.6:9b [-Limit N]` replays the 9 merged-fix cases through the
  production flow (LOCAL_CODER.md prompt, located code, commit, retry; the maintainer's tests are removed and used only to judge).
  Results: `bench\replay-prod-<name>-results.json`. The plain `-Run` (no `-Prod`) only measures raw model ability and over-states
  production success (mimo 8/9 there). Run it while the bot is idle: it shares the GPU.

## PR-yield changes (added 2026-12-19 19:40)
- **Easiness ranking**: labels like good-first/easy/docs/typo boost; feature/refactor/design titles, long bodies and
  busy threads penalise; triage "size" weighs heavily (small +6, large -8). Labels searched: `issueLabels`.
- **CONTRIBUTING optional**: repos without one are vetted via README / PR template / AI-policy files instead.
  Issues are dropped if labelled feedback/needs-design/question/blocked/etc., or if a commenter offered a PR.
- **Coder order by size**: small issues go to qwen first; medium/large go to Gemini Helium (`agy`) first.
- **Typo mode** (`typoMode`, Stage 1c): codespell scans English `.md/.rst` docs of vetted repos (no changelogs,
  translations, tests); 1-`typoMaxFixes` hits; Gemini (or Ollama) rejects identifiers/names/URLs; the bot commits,
  pushes and opens the PR itself (no Claude). One typo PR per repo per `typoRepoCooldownDays` (30); repos whose docs
  discourage typo/cosmetic PRs are skipped. Needs `pip install --user codespell`.
- **Claude fallback**: only after local coders, ruff and typo mode fail; `claudeFallbackModel` (sonnet), capped at
  `claudeFallbackBudgetUsd` ($0.60) per run. Reviews still use `claudeMaxBudgetUsd`.
## External-review pack (added 2026-12-19 ~21:00; from Gemini + ChatGPT reviews)
1. **Global issue-first discovery**: GraphQL `search(type:ISSUE)` per language x label (`searchLabels`, `searchPages`,
   `priorityLanguages` get all labels, others the first two), sorted by reactions/interactions, with
   `no:assignee -linked:pr comments:<=N`. Repo stars/size/licence/activity come in the same call
   (`maxRepoSizeKb` 100 MB). Old repo-first search is only a fallback (`minGlobalRepos`).
2. **Planner + deterministic setup**: before a coder runs, `Get-FixPlan` (Gemini, Ollama fallback via
   `Invoke-SmallLlm`) gets repo tree + ripgrep hits -> {feasible, targetFiles, rootCause, editPlan, testCmd}.
   Infeasible issues are skipped without spending coder time. `Invoke-ProjectSetup` installs deps itself
   (venv+pip / npm ci / go mod download / cargo fetch; `setupTimeoutMinutes`).
3. **Watchdog**: `Wait-CoderProcess` kills a coder with no edits after `noEditAbortMinutes`; the local model (mimo) capped at
   `localMaxTurns`; timeouts `localCoderTimeoutMinutes` (local) / `agyTimeoutMinutes`; 4 candidates per run.
4. **Linters for more languages** (`proactiveLanguages`): ruff (Python), `go vet` (Go), `tsc --noEmit` (TypeScript,
   environment-type error codes filtered out). Error classes only, never style.
5. **Typo mode limits**: `maxTypoPrsPerDay` 2, `typoMinFixes` 2; hits inside code fences/indented code/inline code/
   URLs/link targets/HTML are dropped; the bot applies exactly the vetted fixes itself (no blanket `codespell -w`).
6. **Safety/cost**: review budget `claudeMaxBudgetUsd` 1.25; AGENTS.md / CLAUDE.md / copilot-instructions checked for
   AI bans; repos that require assignment are skipped; rejected repos cached `repoRejectCacheHours` (7 days).
   Note: Claude review sessions start in the bot folder with `--setting-sources project,local`, so a cloned repo's
   `.claude/` hooks are not loaded; local coders run with `--bare`.
7. **Ranking**: "good first issue" only +1 (often reserved for humans); bugs with a traceback/repro +3.
8. **Follow-ups**: bot accounts and boilerplate comments ignored; `maxFollowupsPerPr` 2; `followupBudgetUsd` 0.75.
9. **Ledger**: `ledger.jsonl` records plans, coder attempts, review verdicts, PRs; `.\stats.ps1 [-Days 7]` summarises
   success by model/source/language and the merge rate. **Daily cap** `maxPrsPerDay` 4 (raise once merges prove out).
- Gemini free tier can return 429. `gemini.key` may hold several AI Studio keys, one per line: on a 429 the bot switches to the next key, and only when every key is rate-limited does it use the local model for 10 min (`Invoke-Gemini` cool-off).

- **Git identity**: each clone gets `user.name`/`user.email` set locally to the account's GitHub noreply address
  (there was no global identity, so coder commits could fail).

## Dashboard
http://localhost:7777 â€” started at logon by the `ClaudeOssBotDashboard` task (`dashboard\server.js`, React UI in
`dashboard\src`, rebuild with `npx vite build`). Pop-up window: `msedge --app=http://localhost:7777/`.

## Local models (Ollama)
`mimo-v2.6:9b` (coder + triage; won the real-issue replay, see `bench/replay.ps1`) and `gemma4:12b` (fallback coder). Ollama env: `OLLAMA_CONTEXT_LENGTH=32768`,
`OLLAMA_FLASH_ATTENTION=1`, `OLLAMA_KV_CACHE_TYPE=q8_0`. Benchmark: `bench\bench.ps1` (results in `bench\results.json`).

## Commands
```powershell
cd C:\Users\admin\claude-oss-bot
.\run.ps1 -DryRun                 # discovery + triage only; no Claude, no PR
.\run.ps1                          # a real run now (respects the window rule)
.\install-task.ps1                 # (re)register the scheduled task
Start-ScheduledTask ClaudeOssBot   # trigger the task manually
Get-Content logs\bot.log -Tail 30  # monitor
gh search prs --author "@me" --state open   # see open PRs
.\uninstall.ps1 [-Purge]          # rollback
```

## Notes and risks
- **Runs only while you are signed in to Windows** (it uses your gh and Claude credentials; no password stored).
  If the PC is off at a trigger it runs when next possible, within the same window only.
- **Running a project's tests executes that project's code on this PC.** The â‰¥500-star filter reduces but does not
  remove that risk. For stronger isolation, give the bot a classic GitHub token with only `public_repo` scope
  (`gh auth login --with-token`) so a malicious test could not reach your private repos.
- **Account risk:** some maintainers dislike AI PRs even where not banned; repeated closures can get an account
  flagged. The bot discloses AI use, blocks repos that reject it, caps open PRs and answers reviews, but you own the account.
- Token cost per Claude session is logged (`Claude finished: ... cost=`). Sessions stop at `claudeMaxBudgetUsd`.



## Self-work mode (the bot improves itself)

The backlog is the open issues labelled `self-work` in this repo (add one from the dashboard's Self-work panel or with
`gh issue create --label self-work`). Label `coder:local` to give an issue to the local model, `dummy` for a trial that is never merged.

- **Start:** dashboard → Self-work → *Work on the bot*, or `Start-ScheduledTask ClaudeOssBotSelfWork`
  (or `.\self-work.ps1 [-Issue N] [-Max N]`). It waits for a running OSS run to finish (same lock).
- **Gemini quota:** agy coders, reviews and audits pause below the weekly/5-hour reserve (`agyReserveWeeklyPct`,
  `agyReserveShortPct`) and once `agyDailyMaxPct` points of the weekly quota are used in a day (0 = no daily limit).
- **Per issue:** the self coder (`selfCoder`, mimo by default) codes on (if it makes no changes or fails the checks, `selfFallbackCoder` codes it once from scratch) branch `self/issue-N` in `selfwork\issue-N` (a git worktree, never the live
  folder) → the bot runs `tests\check.ps1` → PR → a fresh Helium session (`selfReviewer`) reviews it and comments →
  one fix round if the checks fail or the review asks for changes. Labels: `helium-approved` / `helium-changes`;
  `needs-claude` when the diff touches protected parts (`selfProtectedPaths`, `selfProtectedRx`).
- **Merge:** only Claude, at 08:30 (`ClaudeOssBotSelfMerge`, or *Merge pass now*): the bot re-runs the checks on current main
  and drops conflicting PRs, then one short Claude session (cap `selfMergeBudgetUsd`) sees just the diffs plus Helium's
  review and answers merge/hold. Merged PRs keep their branches; the live folder is synced and the dashboard rebuilt.
- **Watch:** dashboard → *IDE* shows the working copy being edited (explorer, editor with changed lines, the model's steps).
- **Checks:** `tests\check.ps1` = parse all scripts, JSON files, `tests\unit.ps1` (pacing, sampling, Claude limit, coder
  order, size gate, templates, pools), dashboard server syntax and build. Every change must pass it.
