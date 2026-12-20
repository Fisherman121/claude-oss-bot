# Replay benchmark: real bug fixes merged by maintainers, replayed against coder models (SWE-bench style, small).
#   .\bench\replay.ps1 -Collect [-Cases 8]            in repos the bot already vetted, find merged PRs that close an issue and add a regression test (Python with
#                                                      pytest, JS/TS with jest/vitest); keep only cases where the test fails on
#                                                      the old code and passes with the maintainer's fix. Prepared in bench\replay\.
#   Models: Ollama names, agy:<name>, or lcpp:<name> for a llama-server on http://127.0.0.1:8090 (e.g. PrismML's fork).
#   .\bench\replay.ps1 -Run -Prod -Tag baseline -Models mimo-v2.6:9b   same cases through the PRODUCTION flow (LOCAL_CODER.md, located-code context, commit,
#                                                      retry/salvage; maintainer tests removed). Results: bench\replay-prod-<Tag>-results.json.
#   .\bench\replay.ps1 -Run -Models qwen3.5:9b,...     each model gets the issue + the failing test and must make it pass without
#                                                      editing the test, under the bot's own limits (Invoke-LocalCoder: same turns,
#                                                      timeouts, tool permissions). Results: bench\replay-results.json.
# Nothing here touches the bot's config, state or live view.
param([switch]$Collect, [switch]$Run, [string[]]$Models = @(), [int]$Cases = 8, [int]$Scan = 60, [double]$NoEditMinutes = 0, [switch]$SkipDone, [int]$Limit = 0, [double]$TimeoutMinutes = 0, [int]$MaxTurns = 0, [switch]$Prod, [string]$Tag = 'prod')
$ErrorActionPreference = 'Continue'
$Bot = Split-Path $PSScriptRoot -Parent
$utf8 = New-Object System.Text.UTF8Encoding $false
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
$env:GH_PROMPT_DISABLED = '1'; $env:GIT_TERMINAL_PROMPT = '0'
$cfg = Get-Content (Join-Path $Bot 'config.json') -Raw | ConvertFrom-Json
if ($NoEditMinutes -gt 0) { $cfg.noEditAbortMinutes = $NoEditMinutes }
if ($TimeoutMinutes -gt 0) { $cfg.localCoderTimeoutMinutes = $TimeoutMinutes }   # hard cap per attempt
if ($MaxTurns -gt 0) { $cfg.localMaxTurns = $MaxTurns }   # e.g. give slower thinkers more time before the no-edit abort
$pe = $null; $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Bot 'run.ps1'), [ref]$null, [ref]$pe)
foreach ($f in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) { . ([scriptblock]::Create($f.Extent.Text)) }
function Set-Live($e) { }   # keep the dashboard's live view for the real bot

$Root = Join-Path $PSScriptRoot 'replay'; $LogDir = Join-Path $Root 'logs'; $RunDir = $LogDir; $WorkDir = $Root
foreach ($d in $Root, $LogDir) { if (-not (Test-Path $d)) { New-Item -ItemType Directory $d | Out-Null } }
$CaseFile = Join-Path $Root 'cases.json'; $ResFile = Join-Path $PSScriptRoot $(if ($Prod) { "replay-prod-$Tag-results.json" } else { 'replay-results.json' })
$script:agyCost = @{}
function Say([string]$m) { $l = '{0:HH:mm:ss}  {1}' -f (Get-Date), $m; Write-Host $l; Add-Content (Join-Path $LogDir 'replay.log') $l -Encoding UTF8 }
function G([string]$path) { $o = & git -C $path @args 2>&1; return (@($o) -join "`n") }
$testRx = '(^|/)(tests?|__tests__|spec)/|\.(test|spec)\.[jt]sx?$|(^|/)test_[^/]+\.py$|_test\.py$'

# Python: the set of test ids that failed or errored, read from the whole output file (pytest -rfE summary lines)
$RejFile = Join-Path $Root 'rejected.txt'
function Get-FailedTests([string]$file) {
  $t = Get-Content $file -Raw -ErrorAction SilentlyContinue
  if (-not $t -or $t -notmatch '(?m)\b\d+ (passed|failed)|no tests ran') { return $null }   # no result at all: environment broken
  # the leading comma keeps an empty list a list (PowerShell would turn it into $null = 'no result')
  return ,@([regex]::Matches($t, '(?m)^(?:FAILED|ERROR) (\S+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
}

function Get-TestCmd([string]$lang, [string]$path, [string[]]$tests) {
  $t = ($tests | ForEach-Object { $_ }) -join ' '
  if ($lang -eq 'Python') { return ".venv\Scripts\python -m pytest -q -rfE -o addopts= $t" }
  $pj = $null; try { $pj = Get-Content (Join-Path $path 'package.json') -Raw | ConvertFrom-Json } catch {}
  $deps = @(); foreach ($k in 'dependencies', 'devDependencies') { if ($pj.$k) { $deps += $pj.$k.PSObject.Properties.Name } }
  $script0 = [string]$pj.scripts.test
  if ($deps -contains 'vitest' -or $script0 -match 'vitest') { return "npx --no-install vitest run $t" }
  if ($deps -contains 'jest' -or $script0 -match '\bjest\b') { return "npx --no-install jest $t" }
  if ($deps -contains 'mocha' -or $script0 -match '\bmocha\b') { return "npx --no-install mocha $t" }
  return $null
}

if ($Collect) {
  $have = @(); if (Test-Path $CaseFile) { $h0 = Get-Content $CaseFile -Raw | ConvertFrom-Json; $have = @($h0 | ForEach-Object { $_ }) }
  $seen = @($have | ForEach-Object { $_.url })
  # only repos the bot already vetted (repo-cache.json ok=true): their code was screened before
  $rc = Get-Content (Join-Path $Bot 'repo-cache.json') -Raw | ConvertFrom-Json
  $repos = @($rc.PSObject.Properties | Where-Object { $_.Value.ok -and @('Python', 'TypeScript', 'JavaScript') -contains [string]$_.Value.language } | ForEach-Object { [pscustomobject]@{ repo = $_.Name; lang = [string]$_.Value.language } })
  $pool = @()
  foreach ($r in ($repos | Sort-Object { Get-Random } | Select-Object -First $Scan)) {
    $j = Invoke-GhJson pr list -R $r.repo --state merged --limit 25 --json 'url,title'
    $pool += @($j | Where-Object { $_ -and $_.title -match '(?i)\bfix' } | ForEach-Object { [pscustomobject]@{ url = $_.url; title = $_.title; lang = $r.lang; repository = [pscustomobject]@{ nameWithOwner = $r.repo } } })
  }
  Say "Collect: $($pool.Count) merged PRs to screen"
  $repoSeen = @{}
  foreach ($p in ($pool | Sort-Object { Get-Random })) {
    if (@($have).Count -ge $Cases) { break }
    $repo = [string]$p.repository.nameWithOwner; if ($seen -contains $p.url -or $repoSeen[$repo]) { continue }
    if ((Test-Path $RejFile) -and (Get-Content $RejFile) -contains $p.url) { continue }   # rejected earlier: skip without using up the repo
    $v = Invoke-GhJson pr view $p.url --json 'files,additions,deletions,mergeCommit,closingIssuesReferences,number'
    if (-not $v -or -not $v.mergeCommit -or -not @($v.closingIssuesReferences).Count) { continue }
    if ([int]$v.additions + [int]$v.deletions -gt 120) { continue }
    $files = @($v.files | ForEach-Object { [string]$_.path })
    $tests = @($files | Where-Object { $_ -match $testRx }); $src = @($files | Where-Object { $_ -notmatch $testRx })
    if (-not $tests.Count -or $src.Count -lt 1 -or $src.Count -gt 3 -or @($files | Where-Object { $_ -match '(package(-lock)?\.json|lock|requirements|pyproject\.toml|setup\.(py|cfg))$' }).Count) { continue }
    if (@($files | Where-Object { $_ -match '^custom_components/' }).Count) { continue }   # Home Assistant integrations need a full HA test env
    if ($p.lang -eq 'Python' -and @($tests | Where-Object { $_ -notmatch '\.py$' }).Count) { continue }
    if ($p.lang -ne 'Python' -and @($tests | Where-Object { $_ -notmatch '\.[jt]sx?$' }).Count) { continue }
    $size = [int](Invoke-Gh api "repos/$repo" --jq .size); if ($size -gt 60000) { continue }
    $repoSeen[$repo] = $true
    $iss = @($v.closingIssuesReferences)[0]
    $issue = Invoke-GhJson issue view ([string]$iss.number) -R $repo --json 'number,title,body'
    if (-not $issue) { continue }
    $id = ($repo -replace '[^\w]+', '_') + "_$($v.number)"; $dir = Join-Path $Root "case-$id"
    Say "Screening $($p.url) ($($p.lang); $($src.Count) src + $($tests.Count) test file(s))"
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    $null = & git clone -q --no-checkout "https://github.com/$repo.git" $dir 2>&1
    $merge = [string]$v.mergeCommit.oid
    $base = (G $dir rev-parse "$merge^1").Trim()
    if ($base -notmatch '^[0-9a-f]{40}$') { Say '  no base commit'; Add-Content $RejFile $p.url; Remove-Item -Recurse -Force $dir; continue }
    $null = G $dir checkout -q $base
    $null = G $dir checkout $merge '--' @tests
    $setup = Invoke-ProjectSetup $p.lang $dir (Join-Path $LogDir "setup-$id.log")
    if ($p.lang -eq 'Python') { Push-Location $dir; $null = & cmd /c ".venv\Scripts\python -m pip install -q --disable-pip-version-check pytest-asyncio pytest-mock pytest-xdist" 2>&1; Pop-Location }
    if ($p.lang -ne 'Python' -and ((Test-Path "$dir\pnpm-workspace.yaml") -or (Test-Path "$dir\lerna.json") -or (Select-String -Path "$dir\package.json" -Pattern '"workspaces"' -Quiet -ErrorAction SilentlyContinue))) { Say '  monorepo: skip'; Add-Content $RejFile $p.url; Remove-Item -Recurse -Force $dir; continue }
    $cmd = Get-TestCmd $p.lang $dir $tests
    if (-not $cmd) { Say '  no jest/vitest runner'; Add-Content $RejFile $p.url; Remove-Item -Recurse -Force $dir; continue }
    $r1 = Invoke-TestCommand $cmd $dir (Join-Path $LogDir "pre-$id.txt")
    if ($r1.passed) { Say '  test already passes on the old code: skip'; Add-Content $RejFile $p.url; Remove-Item -Recurse -Force $dir; continue }
    # the old code must fail by failing tests, not by a broken environment (import errors, nothing collected)
    if ([string]$r1.tail -notmatch '(?i)\b\d+ failed|Tests:\s.*\d+ failed|\d+ failing|FAIL ') { Say '  old code fails for setup reasons, not the test: skip'; Add-Content $RejFile $p.url; Remove-Item -Recurse -Force $dir; continue }
    $null = G $dir checkout $merge '--' @src
    $r2 = Invoke-TestCommand $cmd $dir (Join-Path $LogDir "post-$id.txt")
    $targets = @()
    if ($p.lang -eq 'Python') {
      # judge only the tests the fix turns green (SWE-bench style): unrelated failures (network, Windows paths) don't matter
      $f1 = Get-FailedTests (Join-Path $LogDir "pre-$id.txt"); $f2 = Get-FailedTests (Join-Path $LogDir "post-$id.txt")
      if ($null -ne $f1 -and $null -ne $f2) { $targets = @($f1 | Where-Object { $f2 -notcontains $_ }) }
      if (-not $targets.Count) { Say "  no test that the maintainer's fix turns green here: skip"; Add-Content $RejFile $p.url; Remove-Item -Recurse -Force $dir; continue }
    } elseif (-not $r2.passed) { Say "  maintainer's fix does not pass here (env/setup): skip"; Add-Content $RejFile $p.url; Remove-Item -Recurse -Force $dir; continue }
    # back to the old source; files the fix added are removed
    foreach ($s in $src) { $null = G $dir checkout $base -- $s; if ($LASTEXITCODE -ne 0) { Remove-Item (Join-Path $dir $s) -Force -ErrorAction SilentlyContinue } }
    $null = G $dir add -A '--' @tests
    $null = & git -C $dir -c user.name=replay -c user.email=replay@localhost commit -q -m 'replay: regression tests' 2>&1
    $have += [pscustomobject]@{ id = $id; url = $p.url; repo = $repo; lang = $p.lang; merge = $merge; base = $base; tests = $tests; src = $src;
      cmd = $cmd; targets = $targets; refLines = [int]$v.additions + [int]$v.deletions; issue = [int]$issue.number; title = [string]$issue.title; body = [string]$issue.body }
    [IO.File]::WriteAllText($CaseFile, (ConvertTo-Json @($have) -Depth 6), $utf8)
    Say "  CASE $($have.Count): $id"
  }
  Say "Collect done: $(@($have).Count) case(s)"
}

if ($Run) {
  $cs0 = Get-Content $CaseFile -Raw | ConvertFrom-Json; $cs = @($cs0 | ForEach-Object { $_ })   # PS 5.1: enumerate after assigning
  $res = @(); if (Test-Path $ResFile) { $r0 = Get-Content $ResFile -Raw | ConvertFrom-Json; $res = @($r0 | ForEach-Object { $_ }) }
  $botRoot = $Bot
  foreach ($m in $Models) {
    # lcpp:<name> -> same harness and limits, but the settings file points it at llama-server instead of Ollama
    $mName = $m; $Bot = $botRoot
    if ($m -like 'lcpp:*') {
      $mName = $m.Substring(5); $Bot = Join-Path $Root 'lcpp'; New-Item -ItemType Directory -Force $Bot | Out-Null
      $st = Get-Content (Join-Path $botRoot 'local-coder-settings.json') -Raw | ConvertFrom-Json
      $st.env.ANTHROPIC_BASE_URL = 'http://127.0.0.1:8090'
      [IO.File]::WriteAllText((Join-Path $Bot 'local-coder-settings.json'), ($st | ConvertTo-Json -Depth 4), $utf8) }
    $tried = 0; $won = 0
    foreach ($c in $cs) {
      $dir = Join-Path $Root "case-$($c.id)"; if (-not (Test-Path $dir)) { continue }
      if ($SkipDone -and @($res | Where-Object { $_.model -eq $m -and $_.case -eq $c.id }).Count) { continue }
      if ($Limit -gt 0 -and $tried -ge $Limit) { break }   # -Limit N: at most N attempts this call (lets a caller yield the GPU between cases)
      if ($tried -ge 3 -and $won -eq 0) { Say "  $m solved 0 of its first 3 cases: eliminated, skipping the rest"; break }
      $tried++
      $null = G $dir reset -q --hard; $null = G $dir clean -fdq -e .venv -e node_modules
      $head = (G $dir rev-parse HEAD).Trim()
      $body = [string]$c.body; if ($body.Length -gt 3000) { $body = $body.Substring(0, 3000) + ' ...' }
      $pf = Join-Path $LogDir "prompt-$($c.id).md"
      [IO.File]::WriteAllText($pf, @"
Fix a bug in $($c.repo). The repository is checked out in the current directory with its dependencies installed.

Issue #$($c.issue): $($c.title)
$body

A regression test for this issue was added in: $(@($c.tests) -join ', '). It currently fails.
Run it with: $($c.cmd)
Fix the source code so that the test passes. Keep the change minimal and in the project's style. Do NOT modify any test file.
Run the test again to confirm it passes. You do not need to commit.
"@, $utf8)
      $script:curRepo = $c.repo; $script:curLang = $c.lang; $script:curSource = 'replay'
      Say "Run: $m on $($c.id)$(if ($Prod) { " [prod flow, tag $Tag]" })"
      $t0 = Get-Date
      $out = Join-Path $LogDir ("out-" + ($m -replace '[^\w]+', '_') + "-$($c.id).json")
      $turns = $null; $att = $null
      if ($Prod) {
        # -Prod: the production flow. The tests the maintainer added are removed (the real bot has none), the model gets LOCAL_CODER.md plus the
        # deterministic located-code context (no planner/Gemini), must commit, and goes through Invoke-CoderAttempt (retries/salvage). Judged by the hidden tests below.
        foreach ($t in @($c.tests)) { Remove-Item (Join-Path $dir $t) -Force -ErrorAction SilentlyContinue }
        $null = G $dir update-ref refs/remotes/origin/replay-base $head
        $loc = ''; if (Get-Command Get-LocatedContext -ErrorAction SilentlyContinue) { $loc = [string](Get-LocatedContext $dir @() "$($c.title)`n$body") }
        $plan = "PLANNER NOTES (an automated first look; verify against the code, it can be wrong):`n- Suggested test command: $($c.cmd)" + $(if ($loc) { "`n`n$loc" } else { '' })
        $lrp = Join-Path $LogDir "result-$($c.id).json"; Remove-Item $lrp -ErrorAction SilentlyContinue
        $lp = Expand-Template 'LOCAL_CODER.md' @{ SETUP = 'The project is already set up in this folder (dependencies installed); do not reinstall.'; PLAN = $plan; PATH = $dir; BRANCH = 'replay-work'; ISSUE = $c.issue; REPO = $c.repo; TITLE = $c.title; BODY = $body; RESULT = $lrp }
        [IO.File]::WriteAllText($pf, $lp, $utf8)
        $att = Invoke-CoderAttempt $mName $pf $dir $lrp 'replay-base' $c.id $true
        try { $turns = (Get-Content (Join-Path $RunDir 'local-coder.json') -Raw | ConvertFrom-Json).num_turns } catch {}
      } else { $null = Invoke-LocalCoder $mName $pf $dir $out }
      $secs = [int]((Get-Date) - $t0).TotalSeconds
      $null = G $dir add -A -- . ':!.venv' ':!node_modules' ':!BOT_RESULT.json'; $null = & git -C $dir -c user.name=r -c user.email=r@l commit -q -m attempt 2>&1
      $tamper = (-not $Prod) -and [bool]((G $dir diff --name-only $head HEAD '--' @($c.tests)).Trim())
      $num = @((G $dir diff --numstat $head HEAD) -split "`n" | Where-Object { $_ -match '^\d+\s+\d+\s+' -and $_ -notmatch $testRx })
      $lines = 0; foreach ($l in $num) { $q = $l -split "`t"; $lines += [int]$q[0] + [int]$q[1] }
      $null = G $dir checkout $head '--' @($c.tests)    # judge against the original test, whatever the model did to it
      $r = Invoke-TestCommand ([string]$c.cmd) $dir (Join-Path $LogDir ("test-" + ($m -replace '[^\w]+', '_') + "-$($c.id).txt"))
      $tf = Join-Path $LogDir ("test-" + ($m -replace '[^\w]+', '_') + "-$($c.id).txt")
      $ok = [bool]$r.passed
      if (@($c.targets).Count) { $fl = Get-FailedTests $tf; $ok = ($null -ne $fl) -and -not @($c.targets | Where-Object { $fl -contains $_ }).Count }
      $row = [pscustomobject]@{ model = $m; case = $c.id; lang = $c.lang; solved = $ok -and $lines -gt 0; testsTampered = $tamper
        lines = $lines; refLines = $c.refLines; seconds = $secs; turns = $turns; coderOk = $(if ($att) { [bool]$att.ok } else { $null }); commits = $(if ($att) { [int]$att.commits } else { $null }); mode = $(if ($Prod) { $Tag } else { 'direct' }); at = (Get-Date).ToString('s') }
      if ($row.solved) { $won++ }
      Say "  -> solved=$($row.solved) lines=$lines (maintainer $($c.refLines)) tampered=$tamper ${secs}s turns=$turns"
      $res = @($res | Where-Object { -not ($_.model -eq $m -and $_.case -eq $c.id) }) + $row
      [IO.File]::WriteAllText($ResFile, (ConvertTo-Json @($res) -Depth 4), $utf8)
      $null = & git -C $dir reset -q --hard $head 2>&1
    }
  }
  Say 'Summary:'
  $res | Group-Object model | ForEach-Object { $s = @($_.Group | Where-Object solved).Count; $tn = @($_.Group | Where-Object { $null -ne $_.turns })
    $po = @($_.Group | Where-Object { $_.coderOk -eq $true }).Count
    Say ("  {0,-28} solved {1}/{2}  production-ok {6}  tampered {3}  avg {4}s  avg turns {5}" -f $_.Name, $s, $_.Count, @($_.Group | Where-Object testsTampered).Count, [int](($_.Group | Measure-Object seconds -Average).Average), $(if ($tn.Count) { [int](($tn | Measure-Object turns -Average).Average) } else { 'n/a' }), $po) }
}
