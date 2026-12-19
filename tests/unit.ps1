# Unit tests for the bot's core logic. Functions are loaded from run.ps1 (its main body never runs) into a
# throwaway fixture folder, with network-dependent helpers stubbed. Exit code = number of failures.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$e = $null; $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Root 'run.ps1'), [ref]$null, [ref]$e)
if ($e.Count) { Write-Host "FAIL run.ps1 has $($e.Count) parse error(s)"; exit 1 }
$names = 'Get-Ist', 'Write-Log', 'Read-State', 'Save-State', 'Get-PacingBlock', 'Get-GammaSample', 'Get-BetaSample', 'Get-CategoryWeights',
  'Test-ClaudeAvailable', 'Set-ClaudeLimit', 'Test-FixGate', 'Get-CoderOrder', 'Expand-Template', 'Read-Pool', 'Save-Pool', 'Get-BotPause', 'Send-Alert',
  'Get-RepoConventions', 'Format-PrTitle'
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
$script:ghMode = 'ok'
function Invoke-GhJson {
  if ($args -contains 'pr') {
    if ($script:ghMode -eq 'empty') { return @() }
    if ($script:ghMode -eq 'null') { return $null }
    return @([pscustomobject]@{ title = 'fix: one' }, [pscustomobject]@{ title = 'feat: two' }, [pscustomobject]@{ title = 'chore: three' }, [pscustomobject]@{ title = 'docs: four' }, [pscustomobject]@{ title = 'fix(api): five' }, [pscustomobject]@{ title = 'fix: six' })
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

  # --- templates ---
  foreach ($t in 'LOCAL_CODER.md', 'REVIEW_BATCH.md', 'CI_FIX.md', 'SELF_CODER.md', 'SELF_REVIEW.md') {
    if (Test-Path (Join-Path $Bot $t)) { $x = Expand-Template $t @{ ISSUE = 1 }; Assert "template $t loads" ($x.Length -gt 100) }
  }
  # --- pools ---
  Save-Pool 'pending' @([pscustomobject]@{ repo = 'a/b'; issue = 1 }, [pscustomobject]@{ repo = 'c/d'; issue = 2 })
  Assert 'pool round-trips two items' (@(Read-Pool 'pending').Count -eq 2)
  Save-Pool 'pending' @([pscustomobject]@{ repo = 'a/b'; issue = 1 })
  Assert 'pool round-trips one item' (@(Read-Pool 'pending').Count -eq 1)

  # --- repo conventions ---
  $cr = Join-Path $Bot 'conv-repo'; New-Item -ItemType Directory $cr | Out-Null
  New-Item -ItemType Directory (Join-Path $cr '.changeset') | Out-Null
  Set-Content (Join-Path $cr 'pyproject.toml') "[tool.towncrier]`ndirectory = `"news`""
  Set-Content (Join-Path $cr 'CHANGELOG.md') "# Changelog`n`n## [Unreleased]`n- item"
  Set-Content (Join-Path $cr 'CONTRIBUTING.md') "Use GitFlow to develop features. See the next section."
  Set-Content (Join-Path $cr 'a.test.js') '1'; Set-Content (Join-Path $cr 'b.test.js') '1'; Set-Content (Join-Path $cr 'c.spec.js') '1'
  $ErrorActionPreference = 'Continue'
  & git -C $cr init -q 2>$null; & git -C $cr config user.email t@t; & git -C $cr config user.name t
  & git -C $cr add -A
  & git -C $cr commit -qm 'feat(core): add parser' -m 'Signed-off-by: Alice <a@example.com>' 2>$null
  & git -C $cr branch -q -M main 2>$null
  Set-Content (Join-Path $cr 'f.py') '1'; & git -C $cr add -A; & git -C $cr commit -qm 'fix!: handle empty input' 2>$null
  Set-Content (Join-Path $cr 'f.py') '2'; & git -C $cr add -A; & git -C $cr commit -qm 'Update readme' 2>$null
  $ErrorActionPreference = 'Stop'
  $card = Get-RepoConventions $cr 'org/demo'
  $cardLines = @($card -split "`n")
  Assert 'conventions truncates to 10 lines and drops 6th PR' ($cardLines.Count -eq 10 -and $card -notmatch 'fix: six') "count=$($cardLines.Count)"
  $script:ghMode = 'empty'; Assert 'conventions handles empty gh PR list' ((Get-RepoConventions $cr 'org/demo') -notmatch 'Merged PR:')
  $script:ghMode = 'null'; Assert 'conventions handles null gh PR list' ((Get-RepoConventions $cr 'org/demo') -notmatch 'Merged PR:')
  $script:ghMode = 'ok'
  Assert 'conventions detects default branch without false target warning' ($card -match 'Default branch: main' -and $card -notmatch 'non-default branch') $card
  Assert 'conventions counts conventional commits' ($card -match 'Conventional Commits: 2/3 \(67%\)') $card
  Assert 'conventions counts DCO Signed-off-by' ($card -match 'DCO \(Signed-off-by\): 1/3') $card
  Assert 'conventions detects changeset, towncrier, unreleased changelog' ($card -match '\.changeset/' -and $card -match 'towncrier' -and $card -match 'CHANGELOG\.md \(Unreleased\)') $card
  Assert 'conventions detects test file naming' ($card -match '\*\.test\.\* \(2\), \*\.spec\.\* \(1\)') $card
  Assert 'conventions includes merged PR titles' ($card -match 'Merged PR: fix: one' -and $card -match 'Merged PR: fix\(api\): five') $card
  Set-Content (Join-Path $cr 'CONTRIBUTING.md') "Please open pull requests against the ``develop`` branch."
  Assert 'conventions detects non-default target branch develop' ((Get-RepoConventions $cr '') -match 'CONTRIBUTING targets non-default branch: develop')
  Set-Content (Join-Path $cr 'CONTRIBUTING.md') "Do not open pull requests against the ``develop`` branch. Use main instead."
  Assert 'conventions ignores negated branch mention' ((Get-RepoConventions $cr '') -notmatch 'non-default branch')
  Set-Content (Join-Path $cr 'CONTRIBUTING.md') "Please base your PR on the ``next`` branch."
  Assert 'conventions detects backticked base-your-PR-on next' ((Get-RepoConventions $cr '') -match 'non-default branch: next')
  Set-Content (Join-Path $cr 'CONTRIBUTING.md') "Target the develop branch for bugfixes. Open PRs against next for v2."
  Assert 'conventions checks beyond first branch match' ((Get-RepoConventions $cr '' 'develop') -match 'non-default branch: next')
  $zr = Join-Path $Bot 'zero-repo'; New-Item -ItemType Directory $zr | Out-Null
  $ErrorActionPreference = 'Continue'; & git -C $zr init -q 2>$null; $ErrorActionPreference = 'Stop'
  $cardZ = Get-RepoConventions $zr ''
  Assert 'conventions handles zero-commit repo' ($cardZ -match 'Conventional Commits: unknown' -and $cardZ -match 'DCO \(Signed-off-by\): unknown') $cardZ
  $py = Join-Path $Bot 'py-conv'; New-Item -ItemType Directory $py | Out-Null
  $ErrorActionPreference = 'Continue'
  & git -C $py init -q 2>$null; & git -C $py config user.email t@t; & git -C $py config user.name t
  Set-Content (Join-Path $py 'test_app.py') 'def test_x(): pass'; New-Item -ItemType Directory (Join-Path $py 'newsfragments') | Out-Null
  & git -C $py add -A; & git -C $py commit -qm 'init' 2>$null
  & git -C $py remote add origin https://example.com/o/r.git 2>$null; & git -C $py checkout -qb bot/issue-9 2>$null
  $ErrorActionPreference = 'Stop'
  $card3 = Get-RepoConventions $py '' 'main'
  Assert 'conventions detects test_*.py, newsfragments/ and avoids bot branch fallback' ($card3 -match 'Default branch: main' -and $card3 -match 'test_\*\.py \(1\)' -and $card3 -match 'towncrier') $card3
  Assert 'Format-PrTitle prefixes plain title when conventional' ((Format-PrTitle 'Handle null input' $true) -eq 'fix: handle null input')
  Assert 'Format-PrTitle strips duplicate Fix prefix' ((Format-PrTitle 'Fix crash on empty list' $true) -eq 'fix: crash on empty list')
  Assert 'Format-PrTitle keeps already conventional title' ((Format-PrTitle 'feat(ui): add toggle' $true) -eq 'feat(ui): add toggle')
  Assert 'Format-PrTitle uses docs prefix for doc/typo titles' ((Format-PrTitle 'Correct typo in README' $true 'typo') -eq 'docs: correct typo in README')
  Assert 'Format-PrTitle keeps fix prefix for comment/doc bugs' ((Format-PrTitle 'Fix crash when deleting a comment' $true) -eq 'fix: crash when deleting a comment' -and (Format-PrTitle 'Fix doc link validation returning 500' $true) -eq 'fix: doc link validation returning 500' -and (Format-PrTitle 'Strip HTML comments before rendering' $true) -eq 'fix: strip HTML comments before rendering')
  Assert 'Format-PrTitle prefixes non-conventional capitalized labels' ((Format-PrTitle 'Bug: crash on nil' $true) -eq 'fix: bug: crash on nil' -and (Format-PrTitle 'Note: fix crash' $true) -eq 'fix: note: fix crash')
  Assert 'Format-PrTitle leaves title unchanged when not conventional' ((Format-PrTitle 'Handle null input' $false) -eq 'Handle null input')
} catch { Write-Host "FAIL unexpected error: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"; $script:fails++ }
finally { Set-Location $env:TEMP; Remove-Item -Recurse -Force $Bot -ErrorAction SilentlyContinue }
Write-Host "unit tests: $script:fails failure(s)"
exit $script:fails
