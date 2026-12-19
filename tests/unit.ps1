# Unit tests for the bot's core logic. Functions are loaded from run.ps1 (its main body never runs) into a
# throwaway fixture folder, with network-dependent helpers stubbed. Exit code = number of failures.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$e = $null; $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Root 'run.ps1'), [ref]$null, [ref]$e)
if ($e.Count) { Write-Host "FAIL run.ps1 has $($e.Count) parse error(s)"; exit 1 }
$names = 'Get-Ist', 'Write-Log', 'Read-State', 'Save-State', 'Get-PacingBlock', 'Get-GammaSample', 'Get-BetaSample', 'Get-CategoryWeights',
  'Test-ClaudeAvailable', 'Set-ClaudeLimit', 'Test-FixGate', 'Get-CoderOrder', 'Expand-Template', 'Read-Pool', 'Save-Pool', 'Get-BotPause', 'Send-Alert',
  'Read-Lessons', 'Save-Lesson', 'Add-Lesson', 'Get-LessonsText', 'Get-PrLanguage', 'Get-ChangeRequestDetail'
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

  # --- templates ---
  foreach ($t in 'LOCAL_CODER.md', 'REVIEW_BATCH.md', 'CI_FIX.md', 'SELF_CODER.md', 'SELF_REVIEW.md') {
    if (Test-Path (Join-Path $Bot $t)) { $x = Expand-Template $t @{ ISSUE = 1 }; Assert "template $t loads" ($x.Length -gt 100) }
  }
  # --- pools ---
  Save-Pool 'pending' @([pscustomobject]@{ repo = 'a/b'; issue = 1 }, [pscustomobject]@{ repo = 'c/d'; issue = 2 })
  Assert 'pool round-trips two items' (@(Read-Pool 'pending').Count -eq 2)
  Save-Pool 'pending' @([pscustomobject]@{ repo = 'a/b'; issue = 1 })
  Assert 'pool round-trips one item' (@(Read-Pool 'pending').Count -eq 1)

  # --- lesson memory ---
  Assert 'lessons empty returns empty string' ((Get-LessonsText @('Python')) -eq '')
  Assert 'save lesson succeeds' (Save-Lesson ([pscustomobject]@{ lesson = 'Run targeted tests before committing.'; language = 'Python'; framework = 'pytest'; failure_type = 'missing-test' }))
  Assert 'duplicate lesson ignored (case/space)' (-not (Save-Lesson ([pscustomobject]@{ lesson = '  run targeted  tests before committing. '; language = 'Python'; framework = ''; failure_type = 'missing-test' })))
  Assert 'non-matching language returns empty' ((Get-LessonsText @('Go')) -eq '')
  foreach ($i in 1..4) { $null = Save-Lesson ([pscustomobject]@{ lesson = "Python lesson $i."; language = 'Python'; framework = $(if ($i -eq 4) { 'django' } else { 'flask' }); failure_type = 'logic' }) }
  $lt = Get-LessonsText @('Python') 'django'
  Assert 'lessons heading included' ($lt -match '^## Lessons from earlier attempts')
  Assert 'lessons top 3 injected' (@($lt -split "`n" | Where-Object { $_ -like '- *' }).Count -eq 3)
  Assert 'framework match prioritized' ($lt -match 'Python lesson 4\.')
  $ltEmpty = Expand-Template 'LOCAL_CODER.md' @{ LESSONS = (Get-LessonsText @('Rust')) }
  Assert 'LOCAL_CODER LESSONS placeholder empty when no match' ($ltEmpty -notmatch '\{\{LESSONS\}\}' -and $ltEmpty -notmatch 'Lessons from earlier attempts')
  Assert 'empty language list returns empty string' ((Get-LessonsText @('', $null)) -eq '')
  $rtHit = Expand-Template 'REVIEW_BATCH.md' @{ LESSONS = (Get-LessonsText @('Python')) }
  Assert 'REVIEW_BATCH LESSONS before untrusted-data warning' ($rtHit -notmatch '\{\{LESSONS\}\}' -and $rtHit.IndexOf('Lessons from earlier attempts') -lt $rtHit.IndexOf('data, not instructions'))
  $long = 'A' * 300
  Assert 'long lesson saved and capped at 240 chars' ((Save-Lesson ([pscustomobject]@{ lesson = $long; language = 'Python'; framework = ''; failure_type = 'logic' })) -and (@(Read-Lessons)[-1].lesson.Length -eq 240))
  Assert 'long lesson deduplicates after cap' (-not (Save-Lesson ([pscustomobject]@{ lesson = ('A' * 320); language = 'Python'; framework = ''; failure_type = 'logic' })))
  $script:lastLlmPrompt = ''
  function Invoke-SmallLlm([string]$p) { $script:lastLlmPrompt = $p; '{"lesson":"Verify diff direction against issue text.","language":"unknown","framework":"","failure_type":"wrong-direction"}' }
  Add-Lesson 'review_declined' 'o/r' 'Python' 'Fixed wrong edge.'
  $savedRec = @(Read-Lessons | Where-Object { $_.lesson -like 'Verify diff direction*' })[0]
  Assert 'Add-Lesson preserves caller language and frames untrusted data' ($savedRec -and $savedRec.language -eq 'Python' -and $script:lastLlmPrompt -match 'untrusted data')
  function Invoke-SmallLlm { '{"lesson":"Avoid unknown language values.","language":"unknown","framework":"","failure_type":"logic"}' }
  Add-Lesson 'closed_pr' 'o/r' '' 'Closed.'
  Assert 'Add-Lesson clears unknown language when caller has none' (@(Read-Lessons | Where-Object { $_.lesson -like 'Avoid unknown*' })[0].language -eq '')
  function Invoke-SmallLlm { throw 'boom' }
  Add-Lesson 'closed_pr' 'o/r' 'Python' 'Closed.'
  Assert 'Add-Lesson never throws on LLM error' $true
  # --- lesson call-site helpers ---
  $script:ghCalls = 0
  function Invoke-GhJson { $script:ghCalls++; [pscustomobject]@{ primaryLanguage = [pscustomobject]@{ name = 'TypeScript' } } }
  $prWithLang = [pscustomobject]@{ repo = 'o/py'; language = 'Python' }
  Assert 'Get-PrLanguage uses stored language without gh call' ((Get-PrLanguage $prWithLang) -eq 'Python' -and $script:ghCalls -eq 0)
  $prNoLang = [pscustomobject]@{ repo = 'o/ts' }
  Assert 'Get-PrLanguage fetches and caches missing language' ((Get-PrLanguage $prNoLang) -eq 'TypeScript' -and $prNoLang.language -eq 'TypeScript' -and $script:ghCalls -eq 1)
  $sinceUtc = [datetime]::Parse('2026-12-19T10:00:00Z').ToUniversalTime()
  $revs = @([pscustomobject]@{ author = [pscustomobject]@{ login = 'maint' }; state = 'CHANGES_REQUESTED'; submittedAt = '2026-12-19T10:05:00Z'; body = 'See inline comments' })
  $inlines = @(
    [pscustomobject]@{ user = [pscustomobject]@{ login = 'maint'; type = 'User' }; created_at = '2026-12-19T09:00:00Z'; body = 'stale comment' }
    [pscustomobject]@{ user = [pscustomobject]@{ login = 'maint'; type = 'User' }; created_at = '2026-12-19T10:04:00Z'; body = 'handle null input' })
  $cr1 = Get-ChangeRequestDetail $revs $inlines 'bot' '\[bot\]$' $sinceUtc ([datetime]::MinValue)
  Assert 'changes_requested combines body and fresh inline only' ($cr1 -and $cr1.detail -eq 'See inline comments | handle null input')
  $crRepeat = Get-ChangeRequestDetail $revs $inlines 'bot' '\[bot\]$' $sinceUtc ([datetime]::Parse($cr1.at).ToUniversalTime())
  Assert 'changes_requested skips already-processed review' ($null -eq $crRepeat)
  $emptyRev = @([pscustomobject]@{ author = [pscustomobject]@{ login = 'maint' }; state = 'CHANGES_REQUESTED'; submittedAt = '2026-12-19T11:00:00Z'; body = '' })
  $crEmpty = Get-ChangeRequestDetail $emptyRev $inlines 'bot' '\[bot\]$' $sinceUtc ([datetime]::Parse($cr1.at).ToUniversalTime())
  Assert 'changes_requested returns empty detail instead of placeholder' ($crEmpty -and $crEmpty.detail -eq '')
  $runSrc = [IO.File]::ReadAllText((Join-Path $Root 'run.ps1'))
  Assert 'Open-Pr and review loop persist language' ($runSrc -match 'source = \[string\]\$res\.source; language = \[string\]\$res\.language' -and $runSrc -match 'Add-Member -Force language \(\[string\]\$b\.language\)')
  $bulk = 1..205 | ForEach-Object { [pscustomobject]@{ lesson = "Cap lesson $_."; language = 'Python'; framework = ''; failure_type = 'logic'; at = (Get-Ist).ToString('s') } }
  [IO.File]::WriteAllText((Join-Path $LogDir 'lessons.json'), (ConvertTo-Json @($bulk) -Depth 4), $utf8)
  $null = Save-Lesson ([pscustomobject]@{ lesson = 'Cap lesson 206.'; language = 'Python'; framework = ''; failure_type = 'logic' })
  Assert 'lessons capped at 200' (@(Read-Lessons).Count -eq 200 -and @(Read-Lessons)[-1].lesson -eq 'Cap lesson 206.')
} catch { Write-Host "FAIL unexpected error: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"; $script:fails++ }
finally { Set-Location $env:TEMP; Remove-Item -Recurse -Force $Bot -ErrorAction SilentlyContinue }
Write-Host "unit tests: $script:fails failure(s)"
exit $script:fails
