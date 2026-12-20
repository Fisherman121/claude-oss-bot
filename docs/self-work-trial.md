# Self-work trial

`self-work.ps1` is the bot's self-work mode: it turns the open `self-work` issues in this repository into small,
self-contained pull requests on the owner's own `self/issue-N` branches and never merges them itself. It
takes the issue backlog (oldest first, or a single `-Issue N`, or a `-Audit` bug hunt), codes each one with the
configured coder in a detached worktree built from `origin/main`, then verifies the work — `tests/check.ps1` run by the
bot itself, plus the task contract in the issue body (allowed files, max lines) — and only if that passes does it let
Gemini Helium review the diff in a fresh session and comment the verdict on the PR. A failing review or a failed check
goes back to the coder for one fix round, and a coder that makes nothing usable is replaced by the configured fallback
coder. Only after Helium approves does the morning pass let Claude merge, so nothing in the trial mode is ever merged
automatically: the PRs stay open on `self/issue-N` and are only merged by a human at 08:30.