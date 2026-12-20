# Unit tests for the bot's core logic. Functions are loaded from run.ps1 (its main body never runs) into a
# throwaway fixture folder, with network-dependent helpers stubbed. Exit code = number of failures.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$e = $null; $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Root 'run.ps1'), [ref]$null, [ref]$e)
if ($e.Count) { Write-Host "FAIL run.ps1 has $($e.Count) parse error(s)"; exit 1 }
$names = 'Get-Ist', 'Write-Log', 'Read-State', 'Save-State', 'Get-PacingBlock', 'Get-GammaSample', 'Get-BetaSample', 'Get-CategoryWeights',
  'Test-ClaudeAvailable', 'Set-ClaudeLimit', 'Test-FixGate', 'Get-CoderOrder', 'Expand-Template', 'Read-Pool', 'Save-Pool', 'Get-BotPause', 'Send-Alert', 'Get-AgyDayBudget',
  'Get-IssueTokens', 'Get-LocatedContext', 'Get-RetryNote', 'Get-RetryMinutes', 'Get-DirtyFiles', 'Get-PyDependencyGroups', 'Test-LanguageSupported',
  'Test-ClaimText', 'Test-InviteText', 'Write-FileAtomic', 'Invoke-GhOk', 'Format-FollowupReply', 'Get-AiPolicy', 'Get-IssueRisk', 'Get-RepoFailPenalty',
  'Get-ContributingTargetBranch', 'Get-RepoConventions', 'Format-ConventionalTitle'
foreach ($f in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -in $names }, $false)) { . ([scriptblock]::Create($f.Extent.Text)) }

$utf8 = New-Object System.Text.UTF8Encoding $false
$Bot = Join-Path $env:TEMP "oss-unit-$(Get-Random)"; New-Item -ItemType Directory $Bot | Out-Null
$LogDir = Join-Path $Bot 'logs'; New-Item -ItemType Directory $LogDir | Out-Null; $RunDir = $Bot
foreach ($t in 'config.json', 'LOCAL_CODER.md', 'REVIEW_BATCH.md', 'CI_FIX.md', 'SELF_CODER.md', 'SELF_REVIEW.md') { if (Test-Path (Join-Path $Root $t)) { Copy-Item (Join-Path $Root $t) $Bot } }
$StateFile = Join-Path $Bot 'state.json'
$cfg = Get-Content (Join-Path $Bot 'config.json') -Raw | ConvertFrom-Json
# stubs: no network in unit tests
function Get-OwnerType([string]$o) { if ($o -eq 'org') { 'Organization' } else { 'User' } }
function Get-AgyQuota { [pscustomobject]@{ paused = $false } }
function Invoke-SmallLlm { '{"match": true}' }
function Invoke-GhJson {
  if (($args -join ' ') -match 'pr list .*--state merged') {
    return @('fix: a', 'feat: b', 'docs: c', 'test: d', 'chore: e', 'fix: sixth' | ForEach-Object { [pscustomobject]@{ title = $_ } })
  }
  return $null
}

$script:fails = 0
function Assert([string]$name, [bool]$ok, [string]$detail = '') { if ($ok) { Write-Host "PASS $name" } else { Write-Host "FAIL $name $detail"; $script:fails++ } }

try {
  # --- pacing ---
  $now = Get-Ist
  $st = [pscustomobject]@{ windows = @(); blockedRepos = @(); attemptedIssues = @(); prs = @(
      [pscustomobject]@{ url = 'u1'; repo = 'alice/one'; state = 'OPEN'; at = $now.AddDays(-1).ToString('s'); cat = 'plugins' }
      [pscustomobject]@{ url = 'u2'; repo = 'org/two'; state = 'MERGED'; at = $now.AddDays(-5).ToString('s'); cat = 'devtools' }
      [pscustomobject]@{ url = 'u3'; repo = 'org/three'; state = 'OPEN'; at = $now.AddDays(-3).ToString('s'); cat = 'devtools' }
      [pscustomobject]@{ url = 'u4'; repo = 'bob/fresh'; state = 'MERGED'; at = $now.AddHours(-2).ToString('s'); cat = 'plugins' }) }
  Save-State $st
  Assert 'pacing: repo with an open PR is blocked' ([bool](Get-PacingBlock 'alice/one'))
  Assert 'pacing: other repo of a user with an open PR is blocked' ([bool](Get-PacingBlock 'alice/other'))
  Assert 'pacing: merged repo after cooldown is allowed' (-not (Get-PacingBlock 'org/two')) (Get-PacingBlock 'org/two')
  Assert 'pacing: org with one open PR allows another repo' (-not (Get-PacingBlock 'org/four')) (Get-PacingBlock 'org/four')
  Assert 'pacing: cooldown after a recent PR' ((Get-PacingBlock 'bob/fresh') -match 'cooldown')
  Assert 'pacing: a queued fix counts as open' ([bool](Get-PacingBlock 'carol/x' @('carol/x')))
  Assert 'pacing: unknown repo is allowed' (-not (Get-PacingBlock 'dave/new'))

  # --- sampling and category weights ---
  $xs = 1..1500 | ForEach-Object { Get-BetaSample 2 6 }; $m = ($xs | Measure-Object -Average).Average
  Assert 'beta sampler mean ~0.25' ([math]::Abs($m - 0.25) -lt 0.03) "mean=$m"
  Assert 'beta sampler stays in (0,1)' (@($xs | Where-Object { $_ -le 0 -or $_ -ge 1 }).Count -eq 0)
  $w = Get-CategoryWeights
  Assert 'category weights cover all categories + general' ($w.Count -eq (@($cfg.categories).Count + 1)) "count=$($w.Count)"
  Assert 'category weights are within [0,1]' (@($w.Values | Where-Object { $_ -lt 0 -or $_ -gt 1 }).Count -eq 0)
  Assert 'categories.json written' (Test-Path (Join-Path $LogDir 'categories.json'))

  # --- Claude plan limit ---
  Assert 'claude available with no limit file' (Test-ClaudeAvailable)
  Set-ClaudeLimit "Claude AI usage limit reached|$([DateTimeOffset]::Now.AddMinutes(90).ToUnixTimeSeconds())"
  Assert 'claude paused after an epoch limit message' (-not (Test-ClaudeAvailable))
  Remove-Item (Join-Path $LogDir 'claude-limit.json')
  Set-ClaudeLimit '5-hour limit reached - resets 3am'
  $u = [datetime]::Parse((Get-Content (Join-Path $LogDir 'claude-limit.json') -Raw | ConvertFrom-Json).until)
  Assert "claude 'resets 3am' parsed to a 3:00 reset" ($u.Hour -eq 3 -or $u.ToLocalTime().Hour -eq 3 -or $u.Minute -eq 2) "until=$u"
  Remove-Item (Join-Path $LogDir 'claude-limit.json')

  # --- coder order ---
  $o = Get-CoderOrder 'small'
  Assert 'coder order starts with the primary coder' ($o.Count -ge 1 -and ($o[0] -eq $cfg.primaryCoder -or @($cfg.coderAbVariants) -contains $o[0])) ($o -join ',')
  Assert 'coder order keeps an agy fallback after a local primary' ($cfg.primaryCoder -like 'agy:*' -or @($o | Where-Object { $_ -like 'agy:*' }).Count -ge 1) ($o -join ',')
  Assert 'local coders excluded while disabled' (@($o | Where-Object { $_ -notlike 'agy:*' }).Count -eq 0 -or $cfg.localCodersEnabled)

  # --- daily Gemini limit ---
  $d0 = Get-AgyDayBudget $null 0.62 '2026-12-20' 20
  Assert 'daily limit: first reading starts the day' ($d0.spent -eq 0 -and -not $d0.over -and $d0.dayStart.remaining -eq 0.62)
  $d1 = Get-AgyDayBudget $d0.dayStart 0.45 '2026-12-20' 20
  Assert 'daily limit: under the limit' ($d1.spent -eq 17 -and -not $d1.over) "spent=$($d1.spent)"
  $d2 = Get-AgyDayBudget $d0.dayStart 0.41 '2026-12-20' 20
  Assert 'daily limit: over the limit' ($d2.over) "spent=$($d2.spent)"
  $d3 = Get-AgyDayBudget $d0.dayStart 0.41 '2026-12-21' 20
  Assert 'daily limit: a new day starts afresh' (-not $d3.over -and $d3.dayStart.remaining -eq 0.41)
  $d4 = Get-AgyDayBudget $d0.dayStart 1.0 '2026-12-20' 20
  Assert 'daily limit: a weekly reset starts afresh' (-not $d4.over -and $d4.spent -eq 0)
  Assert 'daily limit: 0 turns it off' (-not (Get-AgyDayBudget $d0.dayStart 0.1 '2026-12-20' 0).over)

  # --- pre-review gate ---
  $g = Join-Path $Bot 'gate'; New-Item -ItemType Directory $g | Out-Null
  $ErrorActionPreference = 'Continue'
  & git -C $g init -q 2>$null; & git -C $g config user.email t@t; & git -C $g config user.name t
  Set-Content (Join-Path $g 'a.py') 'x = 1'; & git -C $g add -A; & git -C $g commit -qm base 2>$null; & git -C $g branch -q -M main 2>$null; & git -C $g update-ref refs/remotes/origin/main HEAD
  Set-Content (Join-Path $g 'a.py') 'x = 2'; & git -C $g add -A; & git -C $g commit -qm small 2>$null
  $ErrorActionPreference = 'Stop'
  $iss = [pscustomobject]@{ title = 'x is wrong'; body = 'x should be 2' }
  Assert 'gate passes a one-line fix' (-not (Test-FixGate $g 'main' 'small' $iss)) (Test-FixGate $g 'main' 'small' $iss)
  $ErrorActionPreference = 'Continue'; Set-Content (Join-Path $g 'package-lock.json') '{}'; & git -C $g add -A; & git -C $g commit -qm lock 2>$null; $ErrorActionPreference = 'Stop'
  Assert 'gate rejects an unrequested lockfile change' ((Test-FixGate $g 'main' 'small' $iss) -match 'lockfile')
  $ErrorActionPreference = 'Continue'; & git -C $g rm -q package-lock.json 2>$null; Set-Content (Join-Path $g 'a.py') (1..200 | ForEach-Object { "v$_ = $_" }); & git -C $g add -A; & git -C $g commit -qm big 2>$null; $ErrorActionPreference = 'Stop'
  Assert 'gate rejects an oversized small fix' ((Test-FixGate $g 'main' 'small' $iss) -match 'changed lines')
  Assert 'gate allows the same size for a medium issue' (-not (Test-FixGate $g 'main' 'medium' $iss))

  # --- located code context for the local coder ---
  # candidates: primary language must be one we can build/test
  $lt = @{ 'Python' = $true; 'C#' = $true; 'TypeScript' = $true; 'Swift' = $false; 'CSS' = $false; '' = $false; 'C++' = $false }
  foreach ($k in $lt.Keys) { Assert "language supported: '$k' = $($lt[$k])" ((Test-LanguageSupported $k) -eq $lt[$k]) }
  # claims: who is already on the issue (fixtures from real phrasings)
  $claims = "I'll send a PR for this", "I'd be happy to submit a fix", 'PR incoming', 'PR coming soon', 'On it!', 'Taking this one.',
    "I'm working on this", 'Started working on a fix', 'I have a fix locally', 'Can this be assigned to me?', 'Opened #456 to fix this',
    "I'm going to open a PR tonight", '可以分配给我吗', '私がやります'
  $notClaims = 'Is anyone working on this?', "I'm not working on this myself, PRs welcome", 'Nobody is working on it, feel free to take it',
    'Let me take a look', 'This reproduces on 2.3 as well.', 'Feel free to pick this up!'
  foreach ($c in $claims) { Assert "claim: '$c'" (Test-ClaimText $c) }
  foreach ($c in $notClaims) { Assert "not a claim: '$c'" (-not (Test-ClaimText $c)) }

  # --- issue-picker risk (cases from fixes declined or refused on 2026-12-20) ---
  $r = Get-IssueRisk 'compare: stacked lines cannot be compared' 'This stays open until apexcharts/apexcharts.js#5482 is released.' '' $null
  Assert 'risk: blocked until an upstream release' ($r.delta -le -8) $r.why
  $r = Get-IssueRisk '[Feature request]: add some image examples' 'Some actions may not be described in words.' '' $null
  Assert 'risk: feature-request title' ($r.why -match 'feature') $r.why
  $r2 = Get-IssueRisk '[Feature request]: add some image examples' 'x' '' $null $true
  Assert 'risk: maintainer-wanted feature is penalised less' ($r2.delta -gt $r.delta) "$($r2.delta) vs $($r.delta)"
  $r = Get-IssueRisk 'Quake Terminal will not launch on Fedora Silverblue GNOME 49' 'It times out on startup.' '' $null
  Assert 'risk: environment-only bug with no trace' ($r.why -match 'environment') $r.why
  $r = Get-IssueRisk 'Crash on macOS when saving' "Traceback (most recent call last):`n  File x.py`nValueError: bad" '' $null
  Assert 'risk: environment bug with a trace is not penalised' ($r.why -notmatch 'environment') $r.why
  $r = Get-IssueRisk 'Some rules should be set to warn' 'Perhaps not all rules should be set to error.' '' $null
  Assert 'risk: tentative ask' ($r.why -match 'tentative') $r.why
  $r = Get-IssueRisk 'JSON arrays are replaced, not appended' "Should arrays merge by default, or should this be opt-in?`n**Option 1**: merge always`n**Option 2**: a flag" '' $null
  Assert 'risk: issue weighing options' ($r.why -match 'design options') $r.why
  $r = Get-IssueRisk 'Reduce duplication when getting Groups and Users' 'x' '' $null
  Assert 'risk: vague refactor title' ($r.why -match 'refactor') $r.why
  $r = Get-IssueRisk 'parse() drops the last field' 'Steps to reproduce: call parse("a,b"). Expected output: 2 fields.' '' $null
  Assert 'risk: plain reproducible bug is clean' ($r.delta -eq 0 -and -not $r.drop) $r.why
  $r = Get-IssueRisk 'How do I configure X?' '' '' ([pscustomobject]@{ kind = 'question' })
  Assert 'risk: triage question is dropped' ([bool]$r.drop)
  $r = Get-IssueRisk 'Bug' '' '' ([pscustomobject]@{ kind = 'bug'; reproducible = 'false'; blockedExternally = $false; testableOffline = $false })
  Assert 'risk: triage no-repro + untestable (string false accepted)' ($r.delta -eq -9) "$($r.delta) $($r.why)"
  $r = Get-IssueRisk 'Bug' '' '' ([pscustomobject]@{ kind = 'bug'; reproducible = $true; testableOffline = $true })
  Assert 'risk: triage testable bug gets a bonus' ($r.delta -eq 2) "$($r.delta)"
  $lf = Join-Path $Bot 'ledger-risk.jsonl'; $at = (Get-Ist).ToString('s'); $old = (Get-Ist).AddDays(-30).ToString('s')
  [IO.File]::WriteAllText($lf, (@(
    "{`"ev`":`"review`",`"kind`":`"issue`",`"status`":`"none`",`"repo`":`"a/x`",`"at`":`"$at`"}",
    "{`"ev`":`"review`",`"kind`":`"issue`",`"status`":`"none`",`"repo`":`"a/x`",`"at`":`"$at`"}",
    "{`"ev`":`"review`",`"kind`":`"issue`",`"status`":`"none`",`"repo`":`"a/x`",`"at`":`"$at`"}",
    "{`"ev`":`"coder_refused`",`"repo`":`"b/y`",`"at`":`"$at`"}",
    "{`"ev`":`"review`",`"kind`":`"issue`",`"status`":`"ready`",`"repo`":`"c/z`",`"at`":`"$at`"}",
    "{`"ev`":`"review`",`"kind`":`"issue`",`"status`":`"gate`",`"repo`":`"c/z`",`"at`":`"$at`"}",
    "{`"ev`":`"review`",`"kind`":`"issue`",`"status`":`"none`",`"repo`":`"d/w`",`"at`":`"$old`"}",
    'not json') -join "`n"), $utf8)
  $rp = Get-RepoFailPenalty $lf
  Assert 'repo penalty: capped at 8' ($rp['a/x'] -eq 8) "$($rp['a/x'])"
  Assert 'repo penalty: coder refusal counts' ($rp['b/y'] -eq 3) "$($rp['b/y'])"
  Assert 'repo penalty: approvals and gate failures do not count' (-not $rp.ContainsKey('c/z'))
  Assert 'repo penalty: old declines expire' (-not $rp.ContainsKey('d/w'))
  Assert 'invite: PRs welcome' (Test-InviteText 'Good catch - PRs welcome!')
  Assert 'invite: plain comment is not one' (-not (Test-InviteText 'I see this too.'))
  # atomic writes keep a backup of the previous file
  $af = Join-Path $Bot 'atomic.json'; Write-FileAtomic $af '1'; Write-FileAtomic $af '2'
  Assert 'atomic write: new content and .bak of the old' (((Get-Content $af -Raw) -eq '2') -and ((Get-Content "$af.bak" -Raw) -eq '1'))
  # follow-up replies: mentions and off-GitHub links removed, length capped
  $fr = Format-FollowupReply 'Thanks @alice! Fixed in a1b2 (see https://evil.example/x and https://github.com/o/r/pull/1), cc @bob. Mail me at a@b.co'
  Assert 'follow-up: @mentions removed' (($fr -notmatch '@alice') -and ($fr -notmatch '@bob') -and ($fr -match 'a@b\.co')) $fr
  Assert 'follow-up: only GitHub links kept' (($fr -notmatch 'evil\.example') -and ($fr -match 'github\.com/o/r/pull/1')) $fr
  Assert 'follow-up: capped at 1500 chars' ((Format-FollowupReply ('x' * 3000)).Length -le 1502)
  # AI policy: must-ban / must-not-ban fixtures (README-type docs need a contribution noun; policy docs do not)
  $mustBan = @(
    @('CONTRIBUTING.md', "We do not accept pull requests that were`ngenerated by AI tools."),
    @('README.md', 'Pull requests written by LLMs are closed without review.'),
    @('CONTRIBUTING.md', 'No AI-generated code.'),
    @('CONTRIBUTING.md', 'AI usage: contributions must be understood by the author.'),
    @('AI_POLICY.md', 'AI tools are not allowed in this project.'),
    @('README.md', 'Contributions made with ChatGPT or Copilot will be rejected.'))
  $mustNotBan = @(
    @('README.md', 'Move the cursor to the end of the line; the terminal cannot resize.'),
    @('README.md', 'An autonomous AI agents framework for building LLM apps.'),
    @('README.md', 'LLM responses cannot be cached across sessions.'),
    @('CLAUDE.md', 'This project uses Claude Code; see CLAUDE.md. Do not use `rm -rf`.'),
    @('README.md', 'Generative art demos; refrain from committing large images.'),
    @('CONTRIBUTING.md', 'AI-assisted contributions are welcome if you test them.'))
  foreach ($c in $mustBan) { Assert "AI policy bans: $($c[1])" ((Get-AiPolicy @([pscustomobject]@{ path = $c[0]; text = $c[1] })).banned) }
  foreach ($c in $mustNotBan) { Assert "AI policy allows: $($c[1])" (-not (Get-AiPolicy @([pscustomobject]@{ path = $c[0]; text = $c[1] })).banned) }
  # Python setup: PEP 735 dependency groups
  $toml = "[project]`nname = `"x`"`ndependencies = [`n  `"httpx`",`n]`n[dependency-groups]`ndev = [`n  `"pytest>=8`",`n  `"pytest-asyncio`",`n]`ndocs = [`"mkdocs`"]`ntest = [`"pytest-xdist`"]`n[tool.pytest.ini_options]`naddopts = `"--dist worksteal`"`n"
  $g = @(Get-PyDependencyGroups $toml)
  Assert 'dependency groups: test and dev found, docs skipped, test first' (($g -join ',') -eq 'test,dev') ($g -join ',')
  Assert 'dependency groups: none without the table' (@(Get-PyDependencyGroups "[project]`nname = `"x`"`n[tool.uv]`ndev-dependencies = [`"pytest`"]`n").Count -eq 0)
  Assert 'dependency groups: names after the table ends are ignored' (@(Get-PyDependencyGroups "[dependency-groups]`nlint = [`"ruff`"]`n[tool.x]`ndev = 1`n").Count -eq 0)
  $tk = @(Get-IssueTokens 'Crash in `parse_widget` when WidgetError is raised, see https://example.com/x and widget.py')
  Assert 'issue tokens: backticked, snake_case and *Error names are found' (($tk -contains 'parse_widget') -and ($tk -contains 'WidgetError')) ($tk -join ',')
  Assert 'issue tokens: urls are ignored' (-not @($tk | Where-Object { $_ -match 'https?' }).Count)
  $lc = Join-Path $Bot 'locrepo'; foreach ($d in 'src', 'tests', 'docs', 'node_modules\dep') { New-Item -ItemType Directory -Force (Join-Path $lc $d) | Out-Null }
  $nl = [Environment]::NewLine
  [IO.File]::WriteAllText((Join-Path $lc 'src\widgets.py'), ((1..30 | ForEach-Object { "# filler $_" }) + 'def parse_widget(text):', '    return text.split()', '', 'def other():', '    pass') -join $nl, $utf8)
  [IO.File]::WriteAllText((Join-Path $lc 'src\plain.py'), ('class Plain:', '    def run(self):', '        return 1', 'def helper():', '    pass') -join $nl, $utf8)
  [IO.File]::WriteAllText((Join-Path $lc 'tests\test_widgets.py'), ('from src.widgets import parse_widget', 'def test_it():', '    assert parse_widget("a b")') -join $nl, $utf8)
  [IO.File]::WriteAllText((Join-Path $lc 'docs\CHANGELOG.md'), 'parse_widget was added', $utf8)
  [IO.File]::WriteAllText((Join-Path $lc 'node_modules\dep\index.js'), 'function parse_widget() {}', $utf8)
  if (Get-Command rg -ErrorAction SilentlyContinue) {
    $ctx = Get-LocatedContext $lc @() 'Crash in `parse_widget` when parsing'
    Assert 'located: finds the source file with exact line numbers' ($ctx -match '--- src/widgets\.py' -and $ctx -match '(?m)^\s*31\| def parse_widget') $ctx
    Assert 'located: source is listed before tests' ($ctx.IndexOf('src/widgets.py') -ge 0 -and $ctx.IndexOf('src/widgets.py') -lt $ctx.IndexOf('tests/test_widgets.py'))
    Assert 'located: docs and node_modules are left out' ($ctx -notmatch 'CHANGELOG' -and $ctx -notmatch 'node_modules')
    $small = Get-LocatedContext $lc @() 'Crash in `parse_widget`' 600
    Assert 'located: honours the size cap' ($small.Length -lt 1200) "len=$($small.Length)"
    $pl = Get-LocatedContext $lc @('src/plain.py') 'Crash in `parse_widget`'
    Assert 'located: planner file without a hit is given as an outline' ($pl -match '--- src/plain\.py.*outline only' -and $pl -match 'def helper')
    Assert 'located: planner file comes first' ($pl.IndexOf('src/plain.py') -lt $pl.IndexOf('src/widgets.py'))
    $esc = Get-LocatedContext $lc @('..\..\secret.txt', 'src/missing.py') 'nothing to find here'
    Assert 'located: escaping or missing planner paths give nothing' ($esc -eq '') $esc
  }
  Assert 'located: no repo, no output' ((Get-LocatedContext (Join-Path $Bot 'nope') @() 'x_y_z') -eq '')
  # --- retry after a run without any commit ---
  $sv = Get-RetryNote 'salvage' @(' M src/a.py', '?? scratch.py') ' src/a.py | 4 ++--' 6
  Assert 'retry note: salvage lists the changed files and forbids starting over' ($sv -match 'src/a\.py' -and $sv -match 'scratch\.py' -and $sv -match 'uncommitted' -and $sv -match 'about 6 minutes')
  $nd = Get-RetryNote 'nudge' @() '' 5
  Assert 'retry note: nudge asks for a first edit and allows ok=false' ($nd -match 'first edit' -and $nd -match 'ok=false')
  $rp = Get-RetryNote 'report' @() '' 4
  Assert 'retry note: report asks only for the missing BOT_RESULT.json' ($rp -match 'already committed' -and $rp -match 'BOT_RESULT\.json' -and $rp -match 'Do NOT redo')
  $script:runStart = Get-Date
  Assert 'retry minutes: full allowance at the start of a run' ((Get-RetryMinutes) -eq 6) "$(Get-RetryMinutes)"
  $script:runStart = (Get-Date).AddMinutes(-[double]$cfg.localBudgetMinutes + 2)
  Assert 'retry minutes: capped by what is left of the run budget' ((Get-RetryMinutes) -le 1) "$(Get-RetryMinutes)"
  $script:runStart = $null
  $gr = Join-Path $Bot 'dirtyrepo'; New-Item -ItemType Directory -Force $gr | Out-Null
  $null = & git -C $gr init -q 2>&1; [IO.File]::WriteAllText((Join-Path $gr 'a.txt'), 'x', $utf8)
  New-Item -ItemType Directory -Force (Join-Path $gr '.venv'), (Join-Path $gr 'node_modules') | Out-Null
  [IO.File]::WriteAllText((Join-Path $gr '.venv\v.txt'), 'x', $utf8); [IO.File]::WriteAllText((Join-Path $gr 'node_modules\n.txt'), 'x', $utf8); [IO.File]::WriteAllText((Join-Path $gr 'BOT_RESULT.json'), '{}', $utf8)
  $df = @(Get-DirtyFiles $gr)
  Assert 'dirty files: only real changes count, not setup artefacts or the result file' ($df.Count -eq 1 -and $df[0] -match 'a\.txt') ($df -join '|')

  # --- repo conventions sniffer ---
  $cr = Join-Path $Bot 'convrepo'; New-Item -ItemType Directory -Force (Join-Path $cr '.changeset'), (Join-Path $cr 'changelog.d'), (Join-Path $cr 'src') | Out-Null
  [IO.File]::WriteAllText((Join-Path $cr 'CONTRIBUTING.md'), 'Please open PRs against the `develop` branch.', $utf8)
  [IO.File]::WriteAllText((Join-Path $cr 'pyproject.toml'), "[tool.towncrier]`ndirectory = `"changelog.d`"`n", $utf8)
  [IO.File]::WriteAllText((Join-Path $cr 'CHANGELOG.md'), "# Changelog`n## [Unreleased]`n- note`n", $utf8)
  [IO.File]::WriteAllText((Join-Path $cr 'src\a.test.js'), 'test()', $utf8)
  [IO.File]::WriteAllText((Join-Path $cr 'src\b.test.ts'), 'test()', $utf8)
  [IO.File]::WriteAllText((Join-Path $cr 'src\c.spec.js'), 'spec()', $utf8)
  [IO.File]::WriteAllText((Join-Path $cr 'src\test_d.py'), 'def test_d(): pass', $utf8)
  $ErrorActionPreference = 'Continue'
  & git -C $cr init -q 2>$null; & git -C $cr config user.email t@t; & git -C $cr config user.name t
  & git -C $cr add -A
  & git -C $cr commit -qm 'feat(core): add widget' -m 'Signed-off-by: Alice <a@example.com>' 2>$null
  & git -C $cr branch -q -M main 2>$null; & git -C $cr update-ref refs/remotes/origin/main HEAD; & git -C $cr symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  & git -C $cr commit --allow-empty -qm 'fix: handle null' -m 'Signed-off-by: Bob <b@example.com>' 2>$null
  & git -C $cr commit --allow-empty -qm 'refactor!: drop legacy api' 2>$null
  & git -C $cr commit --allow-empty -qm 'Update README' 2>$null
  $ErrorActionPreference = 'Stop'
  $card = Get-RepoConventions $cr 'org/demo'
  $clines = @($card -split "`n")
  Assert 'conventions: at most 10 lines' ($clines.Count -le 10) "lines=$($clines.Count)"
  Assert 'conventions: detects default branch and non-default target branch' ($card -match 'Default branch: main; CONTRIBUTING targets non-default branch: develop') $clines[0]
  Assert 'conventions: counts conventional commits (3/4 = 75%)' ($card -match 'Conventional Commits: 3/4 \(75%\) - follow style') $card
  Assert 'conventions: detects DCO Signed-off-by' ($card -match 'DCO: Signed-off-by in 2/4 recent commit\(s\)') $card
  Assert 'conventions: detects changeset, towncrier and Unreleased changelog' ($card -match '\.changeset/' -and $card -match 'changelog\.d/' -and $card -match '\[tool\.towncrier\]' -and $card -match 'CHANGELOG\.md \(Unreleased\)') $card
  Assert 'conventions: counts test file naming' ($card -match 'Tests: \*\.test\.\* \(2\)') $card
  Assert 'conventions: includes merged PR titles up to 5 (total <= 10 lines)' ($card -match 'Recent PR: fix: a' -and $card -match 'Recent PR: chore: e' -and $card -notmatch 'sixth') $card
  $cardDev = Get-RepoConventions $cr 'org/demo' 'develop'
  Assert 'conventions: same target branch as default is not flagged' ($cardDev -match 'Default branch: develop$' -or $cardDev -match '(?m)^Default branch: develop\r?$') ($cardDev -split "`n")[0]
  $negDocs = @('Do not open PRs against the `develop` branch; target `main`.', 'The `develop` branch is deprecated. Please submit PRs to `main`.', 'The `next` branch is only used for v2 releases. Bug fixes go to `main`.', 'Automated builds publish from the canary branch nightly.', 'Do not base your PR on `develop`; base it on `main`.', 'Please target the next release.', 'We develop features locally and explain the next step for canary builds.')
  $negBad = @($negDocs | Where-Object { [IO.File]::WriteAllText((Join-Path $cr 'CONTRIBUTING.md'), $_, $utf8); (Get-ContributingTargetBranch $cr 'main') -ne '' })
  Assert 'conventions: negated/deprecated/release-only/prose mentions are not flagged' ($negBad.Count -eq 0) ($negBad -join ' | ')
  $posDocs = @(@('PRs should be targeted at `develop`.', 'develop'), @('Feature branches should be based on `develop`.', 'develop'), @('Target branch is `next`.', 'next'))
  $posBad = @($posDocs | Where-Object { [IO.File]::WriteAllText((Join-Path $cr 'CONTRIBUTING.md'), $_[0], $utf8); (Get-ContributingTargetBranch $cr 'main') -ne $_[1] } | ForEach-Object { $_[0] })
  Assert 'conventions: targeted at / based on / target branch is are detected' ($posBad.Count -eq 0) ($posBad -join ' | ')
  $cr2 = Join-Path $Bot 'convplain'; New-Item -ItemType Directory -Force (Join-Path $cr2 'newsfragments') | Out-Null
  $ErrorActionPreference = 'Continue'
  & git -C $cr2 init -q 2>$null; & git -C $cr2 config user.email t@t; & git -C $cr2 config user.name t
  [IO.File]::WriteAllText((Join-Path $cr2 'newsfragments\1.bugfix'), 'x', $utf8); & git -C $cr2 add -A
  & git -C $cr2 commit -qm 'Initial commit' 2>$null; & git -C $cr2 branch -q -M main 2>$null
  & git -C $cr2 commit --allow-empty -qm 'Another plain commit' 2>$null
  & git -C $cr2 commit --allow-empty -qm 'fix: one conventional commit' 2>$null
  $ErrorActionPreference = 'Stop'
  $card2 = Get-RepoConventions $cr2 ''
  Assert 'conventions: plain repo reports no DCO, towncrier newsfragments, and 1/3 conventional' ($card2 -match 'Conventional Commits: 1/3 \(33%\)' -and $card2 -match 'DCO: no Signed-off-by' -and $card2 -match 'newsfragments/' -and $card2 -match 'Recent merged PRs: none') $card2
  Assert 'title: prefixes conventional repo PR title' ((Format-ConventionalTitle 'Fix crash on empty list (#12)' $card) -eq 'fix: crash on empty list (#12)')
  Assert 'title: keeps already conventional title' ((Format-ConventionalTitle 'fix(cli): keep me' $card) -eq 'fix(cli): keep me')
  Assert 'title: uses feat for Add title and docs for typo' (((Format-ConventionalTitle 'Add retry flag' $card) -eq 'feat: add retry flag') -and ((Format-ConventionalTitle 'Spelling fixes' $card 'typo') -eq 'docs: spelling fixes'))
  Assert 'title: leaves non-conventional repo title unchanged' ((Format-ConventionalTitle 'Fix crash on empty list (#12)' $card2) -eq 'Fix crash on empty list (#12)')
  Assert 'title: classifies test/comment bugs as fix without duplicating word' (((Format-ConventionalTitle 'Tests fail on empty list (#12)' $card) -eq 'fix: tests fail on empty list (#12)') -and ((Format-ConventionalTitle 'Comment parser crashes (#9)' $card) -eq 'fix: comment parser crashes (#9)'))
  Assert 'title: strips matched prefix synonyms for test/docs/feat' (((Format-ConventionalTitle 'Tests for empty list (#12)' $card) -eq 'test: empty list (#12)') -and ((Format-ConventionalTitle 'Docs update installation guide' $card) -eq 'docs: update installation guide') -and ((Format-ConventionalTitle 'Feature dark mode' $card) -eq 'feat: dark mode'))

  # --- templates ---
  foreach ($t in 'LOCAL_CODER.md', 'REVIEW_BATCH.md', 'CI_FIX.md', 'SELF_CODER.md', 'SELF_REVIEW.md') {
    if (Test-Path (Join-Path $Bot $t)) { $x = Expand-Template $t @{ ISSUE = 1 }; Assert "template $t loads" ($x.Length -gt 100) }
  }
  Assert 'template LOCAL_CODER.md injects CONVENTIONS' ((Expand-Template 'LOCAL_CODER.md' @{ CONVENTIONS = 'MARKER_CARD' }) -match 'MARKER_CARD')
  Assert 'template REVIEW_BATCH.md injects CONVENTIONS' ((Expand-Template 'REVIEW_BATCH.md' @{ CONVENTIONS = 'MARKER_CARD' }) -match 'MARKER_CARD')
  # --- pools ---
  Save-Pool 'pending' @([pscustomobject]@{ repo = 'a/b'; issue = 1 }, [pscustomobject]@{ repo = 'c/d'; issue = 2 })
  Assert 'pool round-trips two items' (@(Read-Pool 'pending').Count -eq 2)
  Save-Pool 'pending' @([pscustomobject]@{ repo = 'a/b'; issue = 1 })
  Assert 'pool round-trips one item' (@(Read-Pool 'pending').Count -eq 1)
} catch { Write-Host "FAIL unexpected error: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"; $script:fails++ }
finally { Set-Location $env:TEMP; Remove-Item -Recurse -Force $Bot -ErrorAction SilentlyContinue }
Write-Host "unit tests: $script:fails failure(s)"
exit $script:fails
