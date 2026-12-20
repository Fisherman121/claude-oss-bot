# Self-work trial

`self-work.ps1` is the bot's self-work mode (on hold): it works the open `self-work` issues in this repo into pull
requests on the owner's own `self/issue-N` branches and never merges anything itself. Each issue is coded in its own
`git worktree` created from `origin/main` (branch `self/issue-N`; only the `-Audit` and the morning worktrees are
detached), then the bot itself runs `tests/check.ps1` and the issue's task contract (allowed files, max lines) and
reports the result in the PR body. Helium reviews the diff in a fresh session and comments the verdict on the PR; a
failed check or a breached contract is sent to the coder as feedback for the next fix round (`selfFixRounds`, 1 today)
and the verdict is forced to "changes" if the checks failed. The coder may fall back to the configured fallback coder
when nothing is committed or the checks fail. Only PRs Helium approved are seen by the `-Morning` pass, where Claude
(the `ClaudeOssBotSelfMerge` task, 08:30) merges them with `gh pr merge`; `dummy` trial PRs are held out of that pass,
and the `self/issue-N` branches stay open either way.