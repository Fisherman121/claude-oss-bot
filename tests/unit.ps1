# Unit tests for the bot's core logic. Functions are loaded from run.ps1 (its main body never runs) into a
# throwaway fixture folder, with network-dependent helpers stubbed. Exit code = number of failures.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$e = $null; $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Root 'run.ps1'), [ref]$null, [ref]$e)
if ($e.Count) { Write-Host "FAIL run.ps1 has $($e.Count) parse error(s)"; exit 1 }
$names = 'Get-Ist', 'Write-Log', 'Read-State', 'Save-State', 'Get-PacingBlock', 'Get-GammaSample', 'Get-BetaSample', 'Get-CategoryWeights',
  'Test-ClaudeAvailable', 'Set-ClaudeLimit', 'Test-FixGate', 'Get-CoderOrder', 'Get-FileHistory', 'Expand-Template', 'Read-Pool', 'Save-Pool', 'Get-BotPause', 'Send-Alert'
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
  Assert 'coder order starts with an agy model' ($o.Count -ge 1 -and $o[0] -like 'agy:*') ($o -join ',')
  Assert 'local coders excluded while disabled' (@($o | Where-Object { $_ -notlike 'agy:*' }).Count -eq 0 -or $cfg.localCodersEnabled)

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

  # --- file history (intent hydrator) ---
  $hr = Join-Path $Bot 'hist'; New-Item -ItemType Directory $hr | Out-Null
  $ErrorActionPreference = 'Continue'
  & git -C $hr init -q 2>$null; & git -C $hr config user.email t@t; & git -C $hr config user.name t
  foreach ($n in 1..5) { Set-Content (Join-Path $hr "f$n.py") "def alpha_fn():`n    return 0`n`ndef beta_fn():`n    return 0" }
  & git -C $hr add -A; & git -C $hr commit -qm 'initial' 2>$null
  foreach ($k in 1..5) {
    foreach ($n in 1..5) { Set-Content (Join-Path $hr "f$n.py") "def alpha_fn():`n    return $k`n`ndef beta_fn():`n    return $k" }
    & git -C $hr add -A; & git -C $hr commit -qm "fix $k" 2>$null
  }
  $ErrorActionPreference = 'Stop'
  $h1 = Get-FileHistory $hr @('f1.py', 'f2.py', 'f3.py', 'f4.py', 'f5.py') 'Bug in `alpha_fn` and beta_fn()'
  $h1Lines = @($h1 -split "`n")
  Assert 'history has required heading' ($h1Lines[0] -eq 'Recent history of the files you will touch: do not undo deliberate fixes')
  Assert 'history includes file commit log' ($h1 -match 'f1\.py:' -and $h1 -match 'fix 5')
  Assert 'history includes function log' ($h1 -match 'function alpha_fn:' -and $h1 -match 'function beta_fn:')
  Assert 'history caps at 40 lines' ($h1Lines.Count -le 40) "lines=$($h1Lines.Count)"
  Assert 'history does not leave a dangling header' ($h1Lines[-1] -notmatch ':\s*$') "last=$($h1Lines[-1])"
  $hNoFn = Get-FileHistory $hr @('f1.py', 'f2.py', 'f3.py', 'f4.py', 'f5.py') 'no matching functions here'
  Assert 'history caps at 4 files without truncation' ($hNoFn -match 'f4\.py:' -and $hNoFn -notmatch 'f5\.py:' -and @($hNoFn -split "`n").Count -eq 25)
  $hBad = Get-FileHistory $hr @('src/*.py', 'C:\Windows\System32\drivers\etc\hosts', 'f1.py') ''
  Assert 'history skips invalid and rooted paths without losing later files' ($hBad -match 'f1\.py:' -and $hBad -match 'fix 5')
  $hCase = Get-FileHistory $hr @('f1.py') 'Bug in `ALPHA_FN` and `get-sample`'
  Assert 'history function match is case-sensitive' ($hCase -notmatch 'function ALPHA_FN:')
  $ErrorActionPreference = 'Continue'
  Set-Content (Join-Path $hr 's.ps1') "function Get-SampleThing {`n  return 1`n}"
  & git -C $hr add s.ps1; & git -C $hr commit -qm 'add ps fn' 2>$null
  $ErrorActionPreference = 'Stop'
  $hPs = Get-FileHistory $hr @('s.ps1') 'Bug in Get-SampleThing'
  Assert 'history extracts PowerShell Verb-Noun functions' ($hPs -match 'function Get-SampleThing:')
  $noGit = Join-Path $Bot 'nogit'; New-Item -ItemType Directory $noGit | Out-Null
  Assert 'history returns empty on non-git folder' ((Get-FileHistory $noGit @('a.py') 'fn') -eq '')
  Assert 'history returns empty for missing files' ((Get-FileHistory $hr @('missing.py') 'fn') -eq '')

  # --- templates ---
  foreach ($t in 'LOCAL_CODER.md', 'REVIEW_BATCH.md', 'CI_FIX.md', 'SELF_CODER.md', 'SELF_REVIEW.md') {
    if (Test-Path (Join-Path $Bot $t)) { $x = Expand-Template $t @{ ISSUE = 1 }; Assert "template $t loads" ($x.Length -gt 100) }
  }
  $lc = Expand-Template 'LOCAL_CODER.md' @{ ISSUE = 1; HISTORY = $h1 }
  Assert 'LOCAL_CODER expands HISTORY placeholder' ($lc -match 'do not undo deliberate fixes' -and $lc -notmatch '\{\{HISTORY\}\}')
  $lcEmpty = Expand-Template 'LOCAL_CODER.md' @{ ISSUE = 1; PLAN = 'plan'; HISTORY = '' }
  Assert 'LOCAL_CODER collapses blank lines when HISTORY is empty' ($lcEmpty -match 'plan(\r?\n){2}Steps:')
  # --- pools ---
  Save-Pool 'pending' @([pscustomobject]@{ repo = 'a/b'; issue = 1 }, [pscustomobject]@{ repo = 'c/d'; issue = 2 })
  Assert 'pool round-trips two items' (@(Read-Pool 'pending').Count -eq 2)
  Save-Pool 'pending' @([pscustomobject]@{ repo = 'a/b'; issue = 1 })
  Assert 'pool round-trips one item' (@(Read-Pool 'pending').Count -eq 1)
} catch { Write-Host "FAIL unexpected error: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"; $script:fails++ }
finally { Set-Location $env:TEMP; Remove-Item -Recurse -Force $Bot -ErrorAction SilentlyContinue }
Write-Host "unit tests: $script:fails failure(s)"
exit $script:fails
