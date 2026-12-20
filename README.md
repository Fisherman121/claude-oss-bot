# Claude OSS contribution bot — runbook

Finds small, well-defined issues in open-source projects, has a free coder fix them, has Claude review every fix,
and opens the pull request from the owner's GitHub account. Fully unattended on Windows 11 / PowerShell 5.1.

## Who does what
| Role | Model | Cost |
|---|---|---|
| Discovery, vetting, setup, validation | deterministic PowerShell + `gh` | free |
| Triage and planning | Gemini API (`gemini.key`), local Ollama fallback | free tier |
| Coder | `mimo-v2.6:9b` (Ollama, in the Claude Code harness), then Gemini Helium (High) via `agy` | local / agy quota |
| Reviewer, follow-ups | Claude (Pro plan) — reviews only, never codes (`claudeFallback` false) | plan limits |

## How a run works (`run.ps1`)
1. **Lock** — single instance (mutex `Global\ClaudeOssBot`); a scheduled run waits up to 22 min for a running one.
   Three errors in one window stop further runs in that window (chained runs included).
2. **Refresh own PRs** — merged/closed state. A repo that closes a bot PR unmerged is not targeted again, unless the
   maintainer says they applied the change themselves or the bot closed it.
3. **Lifecycle** — one automatic CI-fix attempt per PR; one ping after `pingAfterDays` (21) of silence (not while
   checks run, not on weekends); close at max(`staleCloseDays` 45, 3 × the repo's median merge time).
4. **Follow-up** — maintainer feedback on an open PR is answered first (fix + push, reply, or withdraw), at most
   `maxFollowupsPerPr` (2) real replies. Replies are capped at 1,500 chars with @mentions and off-GitHub links removed.
5. **Discovery** — GraphQL issue search per language × label (`languages`: Python, TypeScript, JavaScript, Go, Rust,
   Ruby, PHP, Java, Kotlin, C#; matched on the repo's *primary* language), ≥`minStars` 100, licence, active,
   not archived. Issues: unassigned, `minIssueAgeDays`–`maxIssueAgeDays` (3–240) old, ≤`maxIssueComments` (4) comments,
   no linked or duplicate PR, not claimed in comments (`Test-ClaimText`), at most 2 per repo.
6. **Repo vetting** — CONTRIBUTING, AI policy, AGENTS/CLAUDE.md, README, code of conduct, PR template. Repos are skipped
   when a sentence bans AI contributions (`Get-AiPolicy`), when CLA/DCO is required, or when issues need assignment.
   Verdicts cached `repoCacheHours` (72 h); rejections `repoRejectCacheHours` (7 days). `skipRepos` is a manual list.
7. **Triage + plan** — score (velocity, maintainer-filed issue, category sampling, size), then `Get-FixPlan`
   (Gemini) proposes files and an approach. "Not feasible" skips an issue for 10 days.
8. **Setup** — `Invoke-ProjectSetup` installs dependencies itself (venv/pip incl. PEP 735 groups, `npm ci
   --ignore-scripts`, pnpm, Yarn 1/Berry, go, cargo, …).
9. **Coder** — `Get-LocatedContext` adds the relevant code windows to the prompt; the coder fixes, tests and commits.
   One retry (failing tests → test output; no commit → salvage/nudge). Gates before review: size (`Test-FixGate`),
   lockfiles, and for bug-labelled issues a new test that passes without the fix is rejected (`Get-ProofGate`).
10. **Review** — when `reviewBatchSize` (3) fixes wait, one Claude session reviews them all, pushes approved ones to the
    fork and writes a result per fix. The result must match the queued repo/issue/fork/base, the diff must be within
    `maxDiffLines` / `maxChangedFiles` (400 / 10) and the fork branch must be the reviewed commit.
11. **Publish** — caps (`maxPrsPerDay` 12, `maxOpenBotPRs` 10), pacing (1 open PR per repo, 2 after a merge,
    `repoCooldownHours` 48), issue still open and unclaimed, then `gh pr create`. The PR footer says it was opened by an
    automated pipeline and that no human reviewed it first.
- Side modes: proactive linter PRs (ruff / go vet / tsc) only in repos that already merged a bot PR; typo PRs
  (codespell, ≥`typoMinFixes` 5, ≤`maxTypoPrsPerDay` 2).
- **Continuous mode**: a run that made progress starts the next one at once; otherwise the hourly trigger does.

## Safety
- Coders, project setup and test commands run with an empty `GH_CONFIG_DIR`: `gh` is logged out and git has no
  GitHub credentials, so repository code cannot push or call the API as the owner (`Invoke-NoCreds`).
- The local coder runs with `--safe-mode --restricted` (file tools confined to the work tree) and a tool allow/deny list.
- Claude sessions load `hooks/guard.js` (via `--settings`): no `gh api` writes, pushes only `git push fork claude-bot/…`,
  no remote rewrites, no access to `gemini.key` / `ntfy.topic`.
- Every prompt starts with the rule that issue/PR text, logs and code are untrusted data.
- Running a project's tests still executes that project's code on this PC. Stronger isolation: a separate low-privilege
  Windows user with its own `public_repo`-scoped `gh` login.
- Secrets (`gemini.key`, `ntfy.topic`) are gitignored; this repository is public.

## Quotas
- **agy (Helium/Hydrogen share one pool)**: paused below `agyReserveWeeklyPct` / `agyReserveShortPct` and after
  `agyDailyMaxPct` (20) points of the weekly quota in one IST day. If `agy usage` cannot be read, agy pauses 30 min.
  The bot never switches agy accounts: the owner signs in and out by hand. Whatever account is signed in is the one
  the scheduled runs use.
- **Claude**: plan-limit messages pause reviews until the reset; fixes wait (`pendingMaxAgeHours` 96, approved fixes
  `readyMaxAgeHours` 24), expiries are logged. At most `maxReviewsPerHour` (3) sessions.
- **Gemini API**: `gemini.key` holds the owner's single key; no key rotation. On 429 the bot retries once, then uses the
  local model for 10 minutes.

## Files
| Path | Purpose |
|---|---|
| `config.json` | All thresholds and model choices |
| `LOCAL_CODER.md`, `REVIEW_BATCH.md`, `FOLLOWUP.md`, `CI_FIX.md` | Prompts (templates with `{{VARS}}`) |
| `state.json` (+ `.bak`) | PRs, windows, attempted issues, blocked repos; written atomically |
| `pending.json`, `ready.json` | Fixes waiting for review / approved and waiting for a PR slot |
| `ledger.jsonl`, `stats.ps1` | Event log and funnel summary (`.\stats.ps1 [-Days 7]`, replay rows excluded) |
| `logs/bot.log` | One line per step |
| `hooks/guard.js` | PreToolUse guard for Claude sessions |
| `bench/` | Toy bench and real-issue replay (`bench\replay.ps1`); not production numbers |
| `digest.ps1` | Morning digest: `logs/digest.json` + one ntfy alert (`ClaudeOssBotDigest`) |

## Scheduled tasks (`install-task.ps1` registers all, `uninstall.ps1 [-Purge]` removes all)
| Task | When |
|---|---|
| `ClaudeOssBot` | hourly at :00 |
| `ClaudeOssBotPrefetch` | hourly at :35 — dry run (discovery + triage) that warms the queue; its alerts are sent |
| `ClaudeOssBotDashboard` | at logon — http://localhost:7777 (`dashboard\server.js`; UI rebuild `npx vite build`) |
| `ClaudeOssBotSelfWork`, `ClaudeOssBotSelfMerge` | on demand / 08:30 — self-work (loops over the backlog; Claude merges approved PRs at once) |
| `ClaudeOssBotDigest` | daily at 08:45 — morning digest (ntfy + dashboard card) |

## Local models (Ollama)
`mimo-v2.6:9b` codes and triages. `setup-ollama.ps1` sets `OLLAMA_CONTEXT_LENGTH=65536`, `OLLAMA_FLASH_ATTENTION=1`,
`OLLAMA_KV_CACHE_TYPE=q8_0` (user environment; restart Ollama after changing them).

## Commands
```powershell
cd C:\Users\admin\claude-oss-bot
.\run.ps1 -DryRun                     # discovery + triage only
Start-ScheduledTask ClaudeOssBot      # a real run now
Get-Content logs\bot.log -Tail 30     # monitor
.\stats.ps1 -Days 7                   # funnel and merge rate
powershell -File tests\check.ps1      # parse + unit tests + dashboard build; every change must pass
```

## Self-work mode (on hold)
Open issues labelled `self-work` in this repo are coded by `selfCoder` in `selfwork\issue-N` worktrees, checked with
`tests\check.ps1`, reviewed by Helium, and merged only by Claude at 08:30. Only owner-authored issues and PRs are
trusted. Open PRs labelled `helium-changes` (not `dummy` or `revisited`) get one revisit fix round on later work runs
(up to `selfRevisitMax`, default 3), then receive the `revisited` label. Known gaps before re-enabling (from the 2026-12-20 external review): the PR's own `tests\check.ps1` runs
before review, the protected-path list does not protect itself or `config.json`, the merge pass must only trust the
owner's review comment, and dashboard POST endpoints need a token.

## Notes and risks
- Runs only while you are signed in to Windows (it uses your gh, agy and Claude logins).
- Some maintainers dislike automated PRs even where not banned; repeated closures can get an account flagged. The bot
  discloses automation, blocks repos that reject it, caps open PRs and answers reviews, but you own the account.
