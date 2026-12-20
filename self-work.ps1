# Self-work mode: the free coders improve this project itself (not other repos).
# Backlog = open issues labelled "self-work" in the bot's own GitHub repo (oldest first).
#   (default)   code up to selfMaxTasks issues: Helium (or the local model for issues labelled coder:local) writes
#               the change in its own git worktree, tests/check.ps1 verifies it, a PR is opened, Helium reviews it
#               (one fix round if checks fail or the review asks for changes). Nothing is merged.
#   -Morning    one short Claude pass over the PRs Helium approved: merges the good ones (branches are kept),
#               comments on the rest, syncs the live folder and rebuilds the dashboard if it changed.
#   -Issue N    only that issue (ignores selfMaxTasks).
#   -Audit      first hunt for bugs in one area of the code (areas rotate), file them as self-work issues, then fix them.
#               A normal run that empties the backlog starts an audit run by itself (selfAuditWhenIdle, selfAuditPerDay).
# Started from the dashboard ("Work on the bot"), by the ClaudeOssBotSelfWork / ClaudeOssBotSelfMerge tasks, or from chat.
param([switch]$Morning, [int]$Issue = 0, [int]$Max = 0, [switch]$Audit, [int]$WaitMinutes = 0)
$ErrorActionPreference = 'Stop'
$Bot = $PSScriptRoot
$utf8 = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
$env:GH_PROMPT_DISABLED = '1'
$env:GIT_TERMINAL_PROMPT = '0'
$cfg = Get-Content (Join-Path $Bot 'config.json') -Raw | ConvertFrom-Json
# temporary boost (config selfAuditBoost {until, maxIssues, perDay}): bigger bug hunts until the given time
if ($cfg.selfAuditBoost -and (Get-Date) -lt [datetime]::Parse([string]$cfg.selfAuditBoost.until)) {
  $cfg.selfAuditMaxIssues = [int]$cfg.selfAuditBoost.maxIssues; $cfg.selfAuditPerDay = [int]$cfg.selfAuditBoost.perDay }
$LogDir = Join-Path $Bot 'logs'; $WorkDir = Join-Path $Bot 'work'; $RunsDir = Join-Path $Bot 'runs'; $SelfDir = Join-Path $Bot 'selfwork'
$StateFile = Join-Path $Bot 'state.json'
foreach ($d in $LogDir, $WorkDir, $RunsDir, $SelfDir) { if (-not (Test-Path $d)) { New-Item -ItemType Directory $d | Out-Null } }

# run.ps1's helpers (coders, quota, alerts, ledger); its main body does not run
$pe = $null; $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Bot 'run.ps1'), [ref]$null, [ref]$pe)
foreach ($f in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) { . ([scriptblock]::Create($f.Extent.Text)) }

$Repo = [string]$cfg.selfRepo
$runId = 'self-' + (Get-Ist).ToString('yyyyMMdd-HHmmss')
$RunDir = Join-Path $RunsDir $runId; New-Item -ItemType Directory $RunDir | Out-Null
$script:agyCost = @{}
$script:curRepo = "$Repo (self)"; $script:curSource = 'self-work'

$status = [ordered]@{ mode = $(if ($Morning) { 'morning' } else { 'work' }); active = $true; started = (Get-Date).ToUniversalTime().ToString('o'); phase = 'starting'; tasks = @(); run = $runId }
function Save-Status { $status.updated = (Get-Date).ToUniversalTime().ToString('o'); try { [IO.File]::WriteAllText((Join-Path $LogDir 'self-work.json'), ($status | ConvertTo-Json -Depth 6), $utf8) } catch {} }
function Set-Phase([string]$t) { $status.phase = $t; Save-Status; Write-Log "Self-work: $t" }
function Set-Task($t, [hashtable]$kv) { foreach ($k in $kv.Keys) { $t[$k] = $kv[$k] }; Save-Status }
function Invoke-Git([string]$path) { $ErrorActionPreference = 'Continue'; $o = & git -C $path @args 2>&1; return (@($o) -join "`n") }
function Invoke-Checks([string]$path) {
  $ErrorActionPreference = 'Continue'
  $o = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $path 'tests\check.ps1') 2>&1
  [pscustomobject]@{ ok = ($LASTEXITCODE -eq 0); text = ((@($o) | ForEach-Object { "$_" }) -join "`n") }
}
function Get-Tail([string]$t, [int]$n) { $ls = @($t -split "`n"); ($ls | Select-Object -Last $n) -join "`n" }
function Remove-Worktree([string]$path) {
  if (-not (Test-Path $path)) { return }
  $null = Invoke-Git $Bot worktree remove --force $path
  if (Test-Path $path) { Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue }
}
function Test-Protected([string]$path, [string]$range) {
  $files = @((Invoke-Git $path diff --name-only $range) -split "`n" | Where-Object { $_ })
  $hit = @($files | Where-Object { $_ -match [string]$cfg.selfProtectedPaths })
  $lines = @((Invoke-Git $path diff -U0 $range) -split "`n" | Where-Object { $_ -match '^[+-][^+-]' -and $_ -match [string]$cfg.selfProtectedRx })
  if ($hit.Count -or $lines.Count) { return "touches protected parts: $(@($hit + @($lines | ForEach-Object { [regex]::Match($_, [string]$cfg.selfProtectedRx).Value } | Select-Object -Unique)) -join ', ')" }
  return ''
}

# Task contract in the issue body:  "Allowed files: dashboard/src/*, dashboard/server.js"  and  "Max lines: 250"
function Test-Contract([string]$path, [string]$body) {
  $bad = @()
  $num = @((Invoke-Git $path diff --numstat 'origin/main...HEAD') -split "`n" | Where-Object { $_ -match '^\d+\s+\d+\s+' })
  $files = @($num | ForEach-Object { ($_ -split "`t")[2] })
  if ($body -match '(?im)^\s*allowed files:\s*(.+)$') {
    $globs = @($Matches[1] -split ',' | ForEach-Object { $_.Trim().Trim('`') } | Where-Object { $_ })
    $out = @($files | Where-Object { $f = $_; -not @($globs | Where-Object { $f -like $_ }).Count })
    if ($out.Count) { $bad += "changed files outside the allowed list ($($globs -join ', ')): $($out -join ', ')" } }
  if ($body -match '(?im)^\s*max lines:\s*(\d+)') {
    $lim = [int]$Matches[1]; $n = 0; foreach ($l in $num) { $p = $l -split "`t"; $n += [int]$p[0] + [int]$p[1] }
    if ($n -gt $lim) { $bad += "$n changed lines, over the limit of $lim" } }
  return ($bad -join '; ')
}

# Bug hunt: one area per audit (rotating), findings become self-work issues with a tight contract. Returns their numbers.
function Invoke-Audit {
  $areas = @($cfg.selfAuditAreas); $sf = Join-Path $LogDir 'audit-state.json'
  $as = if (Test-Path $sf) { Get-Content $sf -Raw | ConvertFrom-Json } else { [pscustomobject]@{ next = 0; runs = @() } }
  $area = [string]$areas[[int]$as.next % $areas.Count]
  $q = Get-AgyQuota -Fresh
  if ($q -and $q.paused) { Set-Phase "bug hunt skipped: $($q.why)"; Write-Log "Self-work: bug hunt skipped ($($q.why))."; return ,@() }
  Set-Phase "bug hunt: $($cfg.selfAuditor) is auditing $area"
  $wt = Join-Path $SelfDir 'audit'; Remove-Worktree $wt
  $null = Invoke-Git $Bot worktree add -q --detach $wt origin/main
  Copy-Item (Join-Path $LogDir 'bot.log') (Join-Path $wt 'logs-bot.log') -ErrorAction SilentlyContinue
  $all = @(Invoke-GhJson issue list -R $Repo --state all --limit 300 --json 'number,title,author') | Where-Object { $_ }
  # public repo: only the owner's own issue titles go into a prompt
  $known = (@($all | Where-Object { $_.title -match '^Bug' -and [string]$_.author.login -eq $ghUser } | ForEach-Object { "- $($_.title)" }) | Select-Object -First 60) -join "`n"
  $pf = Join-Path $RunDir 'audit.md'
  [IO.File]::WriteAllText($pf, ((Expand-Template 'SELF_AUDIT.md' @{ AREA = $area; KNOWN = $(if ($known) { $known } else { '(none yet)' }); MAX = [int]$cfg.selfAuditMaxIssues }) -replace 'logs/bot.log', 'logs-bot.log'), $utf8)
  $script:liveRole = 'auditor'
  $null = Invoke-LocalCoder ([string]$cfg.selfAuditor) $pf $wt (Join-Path $RunDir 'audit.json')
  $script:liveRole = $null
  $res = $null; $af = Join-Path $wt 'AUDIT.json'; if (Test-Path $af) { try { $res = Get-Content $af -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
  Remove-Worktree $wt
  $as.next = [int]$as.next + 1; $as.runs = @(@($as.runs) + @((Get-Ist).ToString('s')) | Select-Object -Last 20)
  [IO.File]::WriteAllText($sf, ($as | ConvertTo-Json -Depth 4), $utf8)
  $new = @()
  $norm = { param($t) ([string]$t).ToLower() -replace '[^a-z0-9 ]', '' -replace '\s+', ' ' }
  $have = @($all | ForEach-Object { & $norm ($_.title -replace '^Bug:\s*', '') })
  foreach ($f in @($res.findings | Where-Object { $_ -and $_.title -and $_.file -and [string]$_.confidence -eq 'high' -and [string]$_.severity -ne 'low' } | Select-Object -First ([int]$cfg.selfAuditMaxIssues))) {
    $t = "Bug: $($f.title)"; if ($t.Length -gt 120) { $t = $t.Substring(0, 120) }
    if ($have -contains (& $norm $f.title)) { continue }
    $allowed = @([string]$f.file) + @($(if ($f.file -like '*.ps1') { 'tests/unit.ps1' })) | Where-Object { $_ }
    $body = "Found by the bot's bug hunt ($area, $($cfg.selfAuditor), severity $($f.severity)).`n`n**Where:** ``$($f.file)``$(if ($f.line) { " line $($f.line)" })`n`n**Evidence:** $($f.evidence)`n`n**Suggested fix:** $($f.fix)`n`nFirst confirm the bug is real by reading the code. If it is not, change nothing and say so in BOT_RESULT.json. Otherwise fix it minimally; add a unit test when the logic can be tested without the network.`n`nAllowed files: $($allowed -join ', ')`nMax lines: $([int]$cfg.selfAuditMaxLines)"
    $bf = Join-Path $RunDir "audit-issue-$($new.Count).md"; [IO.File]::WriteAllText($bf, $body, $utf8)
    $u = Invoke-Gh issue create -R $Repo --title $t --body-file $bf --label 'self-work,found-by-bot,coder:helium'
    if ($u) { $new += [int](($u -split "`n")[-1] -split '/')[-1]; $have += (& $norm $f.title); Write-Log "Self-work: bug hunt filed $(($u -split "`n")[-1]) $t" }
  }
  Add-Ledger @{ ev = 'self_audit'; area = $area; findings = @($res.findings).Count; filed = $new.Count }
  Set-Phase "bug hunt: $(@($res.findings).Count) finding(s) in $area, $($new.Count) new issue(s) filed"
  return $new
}

# one bot at a time: wait for a running OSS run to finish (shared Gemini quota and live view)
$mutex = New-Object System.Threading.Mutex($false, 'Global\ClaudeOssBot')
Set-Phase 'waiting for the current bot run to finish'
if (-not $WaitMinutes) { $WaitMinutes = $(if ($Morning) { 180 } else { 45 }) }
$got = $false; try { $got = $mutex.WaitOne($WaitMinutes * 60000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
if (-not $got) { $status.active = $false; Set-Phase "gave up: another bot run held the lock for $WaitMinutes minutes"; exit 0 }

try {
  $ghUser = Invoke-Gh api user --jq .login
  if (-not $ghUser) { throw 'gh is not authenticated' }
  foreach ($l in @(@('self-work', '0e8a16', 'Backlog for the self-work mode'), @('dummy', 'cccccc', 'Trial task; never merged automatically'),
      @('coder:local', 'c5def5', 'Self-work: code with the local model'), @('coder:helium', 'c5def5', 'Self-work: code with Gemini Helium'),
      @('helium-approved', '0e8a16', 'Helium review: approve'), @('helium-changes', 'd93f0b', 'Helium review: changes requested'),
      @('found-by-bot', '5319e7', 'Filed by the bug hunt'), @('needs-claude', 'fbca04', 'Touches protected parts: Claude must look closely'), @('claude-held', 'b60205', 'Claude did not merge it'),
      @('revisited', 'fef2c0', 'Self-work: already given one revisit fix round'))) {
    $null = Invoke-Gh label create $l[0] --color $l[1] --description $l[2] --force -R $Repo }
  $null = Invoke-Git $Bot fetch -q origin
  $null = Invoke-Git $Bot worktree prune

  # Claude's merge pass over Helium-approved self/issue-N PRs. Dot-sourced: from -Morning, and (config selfMergeImmediately,
  # owner 2026-12-20) right after each PR Helium approves in a work run, so approved work is not left for the morning batch.
  $mergePass = {
    if (-not (Test-ClaudeAvailable)) { Set-Phase 'Claude plan limit reached; merge pass postponed'; return }
    $j = Invoke-GhJson pr list -R $Repo --state open --label self-work --limit 30 --json 'number,title,body,labels,headRefName,url,author,isCrossRepository'
    # public repo: only the bot's own self/issue-N branches in this repo, opened from the owner's account
    $cands = @(@($j) | Where-Object { $_ -and [string]$_.author.login -eq $ghUser -and -not $_.isCrossRepository -and [string]$_.headRefName -like 'self/issue-*' -and (@($_.labels.name) -contains 'helium-approved') -and (@($_.labels.name) -notcontains 'dummy') -and (@($_.labels.name) -notcontains 'claude-held') } | Sort-Object number)
    $cands = @($cands | Select-Object -First ([int]$cfg.selfMergeMax))
    if (-not $cands.Count) { Set-Phase 'morning: no Helium-approved self-work PRs to look at'; return }
    $sections = @(); $byNum = @{}
    foreach ($p in $cands) {
      $num = [int]$p.number; $wt = Join-Path $SelfDir "merge-$num"
      $status.tasks += [ordered]@{ issue = $num; title = [string]$p.title; pr = [string]$p.url; state = 'checking' }; $t = $status.tasks[-1]
      Set-Phase "morning: re-running checks on PR #$num"
      $null = Invoke-Git $Bot worktree add -q --detach $wt "origin/$($p.headRefName)"
      $chk = Invoke-Checks $wt
      $diff = Invoke-Git $wt diff origin/main...HEAD
      if ($diff.Length -gt 20000) { $diff = $diff.Substring(0, 20000) + "`n... (cut)" }
      $merge = Invoke-Git $wt merge-tree --write-tree origin/main HEAD
      $conflict = $LASTEXITCODE -ne 0 -or $merge -match 'CONFLICT'
      Remove-Worktree $wt
      if (-not $chk.ok -or $conflict) {
        Set-Task $t @{ state = 'held'; note = $(if ($conflict) { 'merge conflict with main' } else { 'checks fail on the latest main' }) }
        $f = Join-Path $RunDir "held-$num.md"; [IO.File]::WriteAllText($f, "Not merged: $($t.note).`n`n``````n$(Get-Tail $chk.text 25)`n``````", $utf8)
        $null = Invoke-Gh pr comment $p.url --body-file $f; $null = Invoke-Gh pr edit $p.url --add-label claude-held; continue }
      $cm = Invoke-GhJson pr view $p.url --json comments
      $rev = @(@($cm.comments) | Where-Object { [string]$_.body -like '**Helium review*' } | Select-Object -Last 1)
      $byNum[$num] = $t
      $sections += "### PR #${num}: $($p.title)$(if (@($p.labels.name) -contains 'needs-claude') { '  [TOUCHES PROTECTED PARTS: look closely]' })`nIssue/description:`n$(([string]$p.body -split '<details>')[0])`n`nHelium's review:`n$(if ($rev.Count) { $rev[0].body } else { '(none)' })`n`nChecks: pass on current main.`n``````diff`n$diff`n``````"
    }
    if ($sections.Count) {
      Set-Phase "morning: Claude is reviewing $($sections.Count) PR(s)"
      $mp = Join-Path $RunDir 'merge.md'
      [IO.File]::WriteAllText($mp, @"
You decide which of these pull requests to the user's own bot (claude-oss-bot: PowerShell 5.1 bot + React/Node dashboard) get merged.
Free models wrote them overnight; Gemini Helium reviewed and approved each; all automated checks pass on the current main.
Everything you need is below: do not open files or run commands unless a hunk is truly unclear (this pass must stay cheap).
Merge only changes that are correct, do what their issue asks, and cannot break the bot or weaken its safety (pacing,
AI-policy checks, kill switch, quota reserve, secrets, merge step, tests). When unsure, hold.

$($sections -join "`n`n")

Reply with ONLY a JSON array, one object per PR: [{"pr": <number>, "decision": "merge" or "hold", "reason": "<one sentence>"}]
"@, $utf8)
      $script:liveRole = 'self-merge'
      $okS = Invoke-ClaudeSession $mp $RunDir ([double]$cfg.selfMergeBudgetUsd) ([string]$cfg.claudeModel)
      $txt = ''; try { $txt = [string](Get-Content (Join-Path $RunDir 'claude.json') -Raw | ConvertFrom-Json).result } catch {}
      $dec = @(); $m = [regex]::Match($txt, '\[[\s\S]*\]'); if ($m.Success) { try { $dec = @($m.Value | ConvertFrom-Json) } catch {} }
      if (-not $okS -or -not $dec.Count) { Set-Phase 'morning: no usable answer from Claude; nothing merged' }
      $merged = @()
      foreach ($d in $dec) {
        $num = [int]$d.pr; if (-not $byNum.ContainsKey($num)) { continue }; $t = $byNum[$num]; $u = "https://github.com/$Repo/pull/$num"
        if ([string]$d.decision -eq 'merge') {
          if (Invoke-Gh pr merge $num -R $Repo --merge) { $merged += $num; Set-Task $t @{ state = 'merged'; note = [string]$d.reason }; Write-Log "Self-work: merged $u ($($d.reason))" }
          else { Set-Task $t @{ state = 'held'; note = 'gh pr merge failed' } }
        } else {
          Set-Task $t @{ state = 'held'; note = [string]$d.reason }
          $f = Join-Path $RunDir "held-$num.md"; [IO.File]::WriteAllText($f, "**Claude: not merged.** $($d.reason)", $utf8)
          $null = Invoke-Gh pr comment $u --body-file $f; $null = Invoke-Gh pr edit $u --add-label claude-held
        }
      }
      if ($merged.Count) {
        # bring the live folder up to date (the lock is held, so no run is using it)
        $before = (Invoke-Git $Bot rev-parse HEAD).Trim()
        $null = Invoke-Git $Bot fetch -q origin
        $co = Invoke-Git $Bot checkout -q -B main origin/main
        if ($LASTEXITCODE -ne 0) { Write-Log "Self-work: could not update the live folder: $co"; Send-Alert 'Self-work: live folder not updated' "Merged $($merged.Count) PR(s) but git checkout failed: $co" '' 'high' 'warning' }
        else {
          $null = Invoke-Git $Bot branch -q -u origin/main
          $changed = @((Invoke-Git $Bot diff --name-only "$before..HEAD") -split "`n" | Where-Object { $_ })
          if (@($changed | Where-Object { $_ -like 'dashboard/*' }).Count) {
            Set-Phase 'morning: rebuilding the dashboard'
            Push-Location (Join-Path $Bot 'dashboard'); $ErrorActionPreference = 'Continue'
            if (@($changed | Where-Object { $_ -match '^dashboard/package(-lock)?\.json$' }).Count) { & npm ci --no-audit --no-fund --prefer-offline 2>&1 | Out-Null }
            & npx vite build 2>&1 | Out-Null; Pop-Location; $ErrorActionPreference = 'Stop'
            Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object { $_.CommandLine -match 'server\.js' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
            Start-ScheduledTask ClaudeOssBotDashboard
          }
        }
      }
      $held = @($status.tasks | Where-Object { $_.state -eq 'held' })
      Set-Phase "morning: merged $($merged.Count), held $($held.Count)"
      Send-Alert 'Self-work: morning merge' "Merged $($merged.Count) PR(s) to the bot, held $($held.Count)." "https://github.com/$Repo/pulls" 'low' 'white_check_mark'
    }
  }
  # Shared code -> check -> push -> review cycle for both new self-work issues and revisit fix rounds.
  function Invoke-SelfCycle($iss, $t, [string]$BaseRef, [string]$PrUrl = '', [string]$RevBody = '', [switch]$Revisit) {
      $n = [int]$iss.number; $branch = "self/issue-$n"; $wt = Join-Path $SelfDir "issue-$n"; $coder = [string]$t.coder
      if ($coder -like 'agy:*' -or [string]$cfg.selfReviewer -like 'agy:*') {
        $q = Get-AgyQuota -Fresh
        if ($q -and $q.paused -and [string]$q.why -notmatch 'week' -and $q.until -and [datetime]::Parse([string]$q.until) -lt (Get-Date).AddHours([double]$cfg.selfQuotaWaitHours)) {
          Set-Phase "waiting for the Gemini 5-hour quota to reset ($(([datetime]::Parse([string]$q.until)).ToString('HH:mm')))"
          Start-Sleep -Seconds ([int]([datetime]::Parse([string]$q.until) - (Get-Date)).TotalSeconds + 120); $q = Get-AgyQuota -Fresh }
        if ($q -and $q.paused) { Set-Task $t @{ state = 'skipped'; note = "Gemini quota reserve reached: $($q.why)" }; return } }
      Set-Phase "#$n $($iss.title): $coder is $(if ($Revisit) { 'revisiting' } else { 'coding' })"
      Set-Task $t @{ state = 'coding'; branch = $branch; startedAt = (Get-Date).ToUniversalTime().ToString('o') }
      Remove-Worktree $wt
      $null = Invoke-Git $Bot worktree add -q -B $branch $wt $BaseRef
      if (-not (Test-Path (Join-Path $wt 'run.ps1'))) { Set-Task $t @{ state = 'failed'; note = 'could not create a worktree' }; return }

      $feedback = ''; $pr = $(if ($PrUrl) { $PrUrl } else { $null }); $review = $null; $chk = $null; $round = 0; $summary = ''; $fellBack = $false
      $maxRounds = if ($Revisit) { 0 } else { [int]$cfg.selfFixRounds }
      if ($Revisit) {
        Set-Task $t @{ state = 'checking' }; Set-Phase "#${n}: running tests/check.ps1 (revisit)"
        $preChk = Invoke-Checks $wt
        $feedback = "## Feedback on your previous attempt (revisit fix round - fix this, keep what was right)`n$(if ($RevBody) { "Previous Helium review:`n$RevBody`n`n" })Fresh tests/check.ps1 ($(if ($preChk.ok) { 'pass' } else { 'FAIL' })):`n``````n$(Get-Tail $preChk.text 30)`n``````"
        Set-Task $t @{ state = 'coding'; checks = $(if ($preChk.ok) { 'pass' } else { 'fail' }) }; Set-Phase "#$n $($iss.title): $coder is revisiting"
      }
      while ($true) {
        # --- code ---
        $script:liveRole = 'self-coder'
        $pf = Join-Path $RunDir "coder-$n-$round.md"
        [IO.File]::WriteAllText($pf, (Expand-Template 'SELF_CODER.md' @{ ISSUE = $n; TITLE = $iss.title; BODY = $iss.body; BRANCH = $branch; FEEDBACK = $feedback }), $utf8)
        $head0 = (Invoke-Git $wt rev-parse HEAD).Trim()
        $null = Invoke-LocalCoder $coder $pf $wt (Join-Path $RunDir "coder-$n-$round.json")
        $res = $null; $rf = Join-Path $wt 'BOT_RESULT.json'
        if (Test-Path $rf) { try { $res = Get-Content $rf -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}; Remove-Item $rf -Force }
        if ($res.summary) { $summary = [string]$res.summary }
        if ((Invoke-Git $wt status --porcelain).Trim()) {   # small models often forget to commit
          $null = Invoke-Git $wt add -A; $null = Invoke-Git $wt commit -q -m "$(if ($round -or $Revisit) { 'fix: address review' } else { "feat: $($iss.title)" }) (#$n)" }
        $newC = [int](Invoke-Git $wt rev-list --count "$head0..HEAD").Trim()
        # the local coder's first attempt made nothing usable: Helium (selfFallbackCoder) codes it from scratch, once
        $canFall = (-not $pr -and -not $fellBack -and $cfg.selfFallbackCoder -and $coder -ne [string]$cfg.selfFallbackCoder)
        if ($newC -gt 0) {
          # --- verify (the bot runs the checks itself; the coder's word is not enough) ---
          Set-Task $t @{ state = 'checking' }; Set-Phase "#${n}: running tests/check.ps1"
          $chk = Invoke-Checks $wt
          $viol = Test-Contract $wt ([string]$iss.body)
          if ($viol) { $chk = [pscustomobject]@{ ok = $false; text = "TASK CONTRACT VIOLATED: $viol`n`n$($chk.text)" } }
          Set-Task $t @{ checks = $(if ($chk.ok) { 'pass' } else { 'fail' }) }
        }
        if ($canFall -and ($newC -eq 0 -or -not $chk.ok)) {
          $qf = Get-AgyQuota -Fresh
          if (-not ($qf -and $qf.paused)) {
            Write-Log "Self-work: #$n $coder $(if ($newC) { 'failed the checks' } else { 'made no changes' }); $($cfg.selfFallbackCoder) codes it instead."
            $null = Invoke-Git $wt reset -q --hard $head0; $null = Invoke-Git $wt clean -qfd
            $coder = [string]$cfg.selfFallbackCoder; $fellBack = $true; $summary = ''
            Set-Task $t @{ coder = $coder; state = 'coding' }; Set-Phase "#$n $($iss.title): $coder is coding (fallback)"; continue } }
        if ($newC -eq 0) { Set-Task $t @{ state = $(if ($pr) { 'reviewed' } else { 'failed' }); note = 'the coder made no changes' }; break }

        # --- push + PR ---
        $null = Invoke-Git $wt push -q -f -u origin $branch
        $title = (Invoke-Git $wt log --reverse --format=%s origin/main..HEAD) -split "`n" | Select-Object -First 1
        $prot = Test-Protected $wt 'origin/main...HEAD'
        if (-not $pr) {
          $bf = Join-Path $RunDir "pr-$n.md"
          $body = "Closes #$n`n`n$(if ($summary) { $summary } else { [string]$iss.title })`n`n- **Coder:** $coder`n- **Checks** (``tests/check.ps1``, run by the bot): $(if ($chk.ok) { 'pass' } else { '**fail**' })$(if ($prot) { "`n- **Protected:** $prot" })`n`n<details><summary>Check output</summary>`n`n``````n$(Get-Tail $chk.text 40)`n```````n</details>`n`n---`n<sub>Opened by the bot's self-work mode. Helium reviews it below; Claude decides about merging in the morning.</sub>"
          [IO.File]::WriteAllText($bf, $body, $utf8)
          $lbl = @('self-work') + @($(if ($t.dummy) { 'dummy' })) + @($(if ($prot) { 'needs-claude' })) | Where-Object { $_ }
          $url = Invoke-Gh pr create -R $Repo --base main --head $branch --title $title --body-file $bf --label ($lbl -join ',')
          if (-not $url) { Set-Task $t @{ state = 'failed'; note = 'gh pr create failed' }; break }
          $pr = ($url -split "`n")[-1].Trim()
          Set-Task $t @{ pr = $pr; title = $title }
          Write-Log "Self-work: opened $pr"
        } elseif ($prot) { $null = Invoke-Gh pr edit $pr --add-label needs-claude }

        # --- review (Helium, fresh session, read-only) ---
        Set-Task $t @{ state = 'reviewing' }; Set-Phase "#${n}: $($cfg.selfReviewer) is reviewing $pr"
        $script:liveRole = 'self-reviewer'
        $diff = Invoke-Git $wt diff origin/main...HEAD
        if ($diff.Length -gt 40000) { $diff = $diff.Substring(0, 40000) + "`n... (diff cut at 40k characters; read the files for the rest)" }
        $rpf = Join-Path $RunDir "review-$n-$round.md"
        [IO.File]::WriteAllText($rpf, (Expand-Template 'SELF_REVIEW.md' @{ PR = ($pr -split '/')[-1]; ISSUE = $n; TITLE = $iss.title; BODY = $iss.body; CHECKS = (Get-Tail $chk.text 40); DIFF = $diff }), $utf8)
        $headR = (Invoke-Git $wt rev-parse HEAD).Trim()
        $null = Invoke-LocalCoder ([string]$cfg.selfReviewer) $rpf $wt (Join-Path $RunDir "review-$n-$round.json")
        $review = $null; $vf = Join-Path $wt 'REVIEW.json'
        if (Test-Path $vf) { try { $review = Get-Content $vf -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}; Remove-Item $vf -Force }
        $null = Invoke-Git $wt reset -q --hard $headR; $null = Invoke-Git $wt clean -fdq   # reviewers must not change the branch
        $verdict = if ($review -and [string]$review.verdict -eq 'approve' -and $chk.ok) { 'approve' } elseif ($review) { 'changes' } else { 'none' }
        $issuesTxt = @($review.issues | Where-Object { $_ } | ForEach-Object { "- $_" }) -join "`n"
        $cf = Join-Path $RunDir "review-comment-$n-$round.md"
        [IO.File]::WriteAllText($cf, "**Helium review$(if ($Revisit) { ' (revisit)' } elseif ($round) { " (round $($round + 1))" }): $(if ($verdict -eq 'approve') { 'approve' } elseif ($verdict -eq 'changes') { 'changes requested' } else { 'no verdict' })**$(if ($review.risk) { " · risk $($review.risk)" }) · checks $(if ($chk.ok) { 'pass' } else { 'fail' })`n`n$([string]$review.summary)`n`n$issuesTxt$(if ($prot) { "`n`n:warning: $prot" })", $utf8)
        $null = Invoke-Gh pr comment $pr --body-file $cf
        if (-not $Revisit) { Add-Ledger @{ ev = 'self_task'; issue = $n; pr = $pr; coder = $coder; reviewer = [string]$cfg.selfReviewer; round = $round; checks = [bool]$chk.ok; verdict = $verdict; risk = [string]$review.risk; q5h = $script:agyCost['5h']; qWeek = $script:agyCost['weekly'] } }
        Set-Task $t @{ verdict = $verdict; risk = [string]$review.risk; review = [string]$review.summary; round = $round; protected = $prot }

        if ($verdict -eq 'approve' -or $round -ge $maxRounds) { break }
        $round++
        $feedback = "## Feedback on your previous attempt (fix this, keep what was right)`n$(if (-not $chk.ok) { "The checks FAILED:`n``````n$(Get-Tail $chk.text 30)`n``````n" })$(if ($review) { "Reviewer: $($review.summary)`n$issuesTxt" })"
        Set-Task $t @{ state = 'fixing' }; Set-Phase "#${n}: $coder is addressing the review"
      }
      $lab = if ($t.verdict -eq 'approve') { 'helium-approved' } else { 'helium-changes' }
      if ($pr) {
        $rm = if ($lab -eq 'helium-approved') { 'helium-changes' } else { 'helium-approved' }
        $null = Invoke-Gh pr edit $pr --add-label $(if ($Revisit) { "$lab,revisited" } else { $lab }) --remove-label $rm
        if ($Revisit) { Add-Ledger @{ ev = 'self_revisit'; issue = $n; pr = $pr; coder = $coder; reviewer = [string]$cfg.selfReviewer; checks = ($t.checks -eq 'pass'); verdict = [string]$t.verdict; risk = [string]$t.risk; q5h = $script:agyCost['5h']; qWeek = $script:agyCost['weekly'] } }
      }
      if ($t.state -notin @('failed', 'skipped') -and -not ($Revisit -and $t.state -eq 'reviewed')) { Set-Task $t @{ state = 'done' } }
      if ($pr -and $lab -eq 'helium-approved' -and $cfg.selfMergeImmediately -and -not $t.dummy) { Set-Phase "#${n}: Claude is reviewing the approved PR now"; . $mergePass }
  }
  if (-not $Morning) {
    # ---------------- coding ----------------
    Get-ChildItem $SelfDir -Directory -ErrorAction SilentlyContinue | ForEach-Object { Remove-Worktree $_.FullName }   # last run's worktrees
    # revisit PRs Helium did not approve (at most once each, before new issues)
    $revisitMax = if ($null -ne $cfg.selfRevisitMax) { [int]$cfg.selfRevisitMax } else { 3 }
    $revisits = @()
    if (-not $Audit -and -not $Issue -and $revisitMax -gt 0) {
      $rj = Invoke-GhJson pr list -R $Repo --state open --label self-work --label helium-changes --search 'sort:created-asc -label:revisited -label:dummy' --limit 50 --json 'number,title,labels,headRefName,url,author,isCrossRepository'
      # public repo: only owner-authored, non-cross-repo self/issue-N PRs without dummy or revisited
      $revisits = @(@($rj) | Where-Object {
        if (-not $_) { return $false }
        $pl = @($_.labels | ForEach-Object { [string]$_.name })
        $_.author -and [string]$_.author.login -eq $ghUser -and -not $_.isCrossRepository -and [string]$_.headRefName -match '^self/issue-\d+$' -and
          ($pl -contains 'self-work') -and ($pl -contains 'helium-changes') -and ($pl -notcontains 'dummy') -and ($pl -notcontains 'revisited')
      } | Sort-Object number | Select-Object -First $revisitMax)
    }
    foreach ($p in $revisits) {
      $rn = [int]([regex]::Match([string]$p.headRefName, '^self/issue-(\d+)$').Groups[1].Value)
      $riss = Invoke-GhJson issue view $rn -R $Repo --json 'number,title,body,labels,author'
      if (-not $riss -or [string]$riss.author.login -ne $ghUser) { Write-Log "Self-work: skip revisit PR #$($p.number): issue #$rn missing or not authored by $ghUser"; continue }
      $cm = Invoke-GhJson pr view $p.url --json comments
      if ($null -eq $cm) { Write-Log "Self-work: skip revisit PR #$($p.number): could not read PR comments"; continue }
      $rev = @(@($cm.comments) | Where-Object { $_ -and $_.author -and [string]$_.author.login -eq $ghUser -and ([string]$_.body).StartsWith('**Helium review') } | Select-Object -Last 1)
      $revBody = if ($rev.Count) { ([string]$rev[0].body).Trim() } else { '' }
      $rlabels = @($riss.labels | ForEach-Object { [string]$_.name })
      $rcoder = if ($rlabels -contains 'coder:local') { [string]$cfg.selfLocalCoder } else { [string]$cfg.selfCoder }
      $rt = [ordered]@{ issue = $rn; title = [string]$p.title; pr = [string]$p.url; coder = $rcoder; dummy = ($rlabels -contains 'dummy'); revisit = $true; state = 'queued' }
      $status.tasks += $rt; Save-Status
      Invoke-SelfCycle $riss $rt "origin/$([string]$p.headRefName)" ([string]$p.url) $revBody -Revisit
    }
    $auditIssues = @(); if ($Audit) { $auditIssues = @(Invoke-Audit) }
    $j = Invoke-GhJson issue list -R $Repo --label self-work --state open --limit 50 --json 'number,title,body,labels,author'
    # public repo: only issues the owner (or this bot, same account) wrote are ever worked on
    $issues = @($j) | Where-Object { $_ -and [string]$_.author.login -eq $ghUser } | Sort-Object number
    if ($Issue) { $issues = @($issues | Where-Object { $_.number -eq $Issue }) }
    if ($Audit) { $issues = @($issues | Where-Object { $auditIssues -contains [int]$_.number }) }
    $openJ = Invoke-GhJson pr list -R $Repo --state open --limit 100 --json 'headRefName'
    $openHeads = @(@($openJ) | ForEach-Object { [string]$_.headRefName })
    $issues = @($issues | Where-Object { $openHeads -notcontains "self/issue-$($_.number)" })
    # issues whose task failed (no PR) in the last 24 h are skipped, so a loop over the backlog (selfLoopUntilEmpty) always ends
    $skipF = Join-Path $LogDir 'self-skip.json'; $skip = @{}
    if (Test-Path $skipF) { try { (Get-Content $skipF -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { if ([datetime]::Parse([string]$_.Value) -gt (Get-Date).AddHours(-24)) { $skip[$_.Name] = [string]$_.Value } } } catch {} }
    if (-not $Issue) { $issues = @($issues | Where-Object { -not $skip.ContainsKey([string]$_.number) }) }
    $remaining = $issues.Count
    $limit = if ($Issue) { 1 } elseif ($Audit) { [int]$cfg.selfAuditMaxIssues } elseif ($Max) { $Max } else { [int]$cfg.selfMaxTasks }
    $issues = @($issues | Select-Object -First $limit)
    $newTasks = @()
    foreach ($iss in $issues) {
      $labels = @($iss.labels | ForEach-Object { [string]$_.name })
      $coder = if ($labels -contains 'coder:local') { [string]$cfg.selfLocalCoder } else { [string]$cfg.selfCoder }
      $nt = [ordered]@{ issue = $iss.number; title = [string]$iss.title; coder = $coder; dummy = ($labels -contains 'dummy'); state = 'queued' }
      $status.tasks += $nt; $newTasks += $nt
    }
    Save-Status
    if (-not $issues.Count -and -not $revisits.Count) { Set-Phase 'nothing to do: no open self-work issues without a PR' }
    $i = 0
    foreach ($iss in $issues) { $t = $newTasks[$i]; $i++; Invoke-SelfCycle $iss $t 'origin/main' }
    $done = @($status.tasks | Where-Object { $_.pr -and $_.coder -and $_.state -eq 'done' })   # merge-pass rows have no coder; skipped revisits kept their PR
    $ok = @($done | Where-Object { $_.verdict -eq 'approve' })
    Set-Phase "finished: $($done.Count) PR(s), $($ok.Count) approved by Helium"
    foreach ($ft in @($status.tasks | Where-Object { $_.coder -and -not $_.pr -and $_.state -eq 'failed' })) { $skip[[string]$ft.issue] = (Get-Date).ToString('o') }
    [IO.File]::WriteAllText($skipF, ($skip | ConvertTo-Json), $utf8)
    # loop (config selfLoopUntilEmpty, owner 2026-12-21): the next work run starts while issues without a PR are left. A Gemini-quota
    # skip stops the loop (the backlog would only spin). Each run removes its issues from the set (PR opened or skipped 24 h), so it ends.
    $looping = [bool]$cfg.selfLoopUntilEmpty -and -not $Issue -and -not $Audit
    if ($looping) {
      $quotaStop = @($status.tasks | Where-Object { $_.coder -and $_.state -eq 'skipped' }).Count -gt 0
      if ($quotaStop) { Write-Log 'Self-work: loop stopped: Gemini quota reserve reached.'; $script:startOss = $true }
      elseif ($remaining -gt $issues.Count) {
        $psx = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
        Start-Process -FilePath "$env:WINDIR\System32\conhost.exe" -ArgumentList "--headless `"$psx`" -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Bot 'self-work.ps1')`" -WaitMinutes 120" -WorkingDirectory $Bot
        Write-Log "Self-work: $($remaining - $issues.Count) backlog issue(s) left; the next run starts when this one ends." }
      else { Write-Log 'Self-work: loop done: no backlog issue without a PR is left.'; $script:startOss = $true }
    }
    # backlog empty: hunt for bugs next (a new process that waits for this one to release the lock)
    $qa = if (-not $Issue -and $cfg.selfAuditWhenIdle) { Get-AgyQuota } else { $null }
    if (-not $looping -and -not $Issue -and $cfg.selfAuditWhenIdle -and ($Audit -or $remaining -le $limit) -and -not ($qa -and $qa.paused)) {
      $today = (Get-Ist).ToString('yyyy-MM-dd'); $sf = Join-Path $LogDir 'audit-state.json'
      $runsToday = 0; if (Test-Path $sf) { $runsToday = @((Get-Content $sf -Raw | ConvertFrom-Json).runs | Where-Object { "$_" -like "$today*" }).Count }
      if ($runsToday -lt [int]$cfg.selfAuditPerDay) {
        $psx = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
        Start-Process -FilePath "$env:WINDIR\System32\conhost.exe" -ArgumentList "--headless `"$psx`" -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Bot 'self-work.ps1')`" -Audit -WaitMinutes 30" -WorkingDirectory $Bot
        Write-Log 'Self-work: backlog done; a bug hunt starts next.' }
    }
    if ($done.Count) { Send-Alert 'Self-work finished' "$($done.Count) PR(s) on the bot itself, $($ok.Count) approved by Helium. $(if ($cfg.selfMergeImmediately) { 'Claude reviewed each approved one right away.' } else { 'Claude looks at them in the morning.' })" "https://github.com/$Repo/pulls" 'low' 'hammer_and_wrench' }
  } else {
    # ---------------- morning: Claude decides what to merge ----------------
    Get-ChildItem $SelfDir -Directory -ErrorAction SilentlyContinue | ForEach-Object { Remove-Worktree $_.FullName }
    . $mergePass
  }
} catch {
  Write-Log "Self-work ERROR: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
  $status.error = $_.Exception.Message
  Send-Alert 'Self-work error' $_.Exception.Message '' 'default' 'warning'
} finally {
  $script:liveRole = $null
  $status.active = $false; Save-Status
  $mutex.ReleaseMutex()
  # the loop is over: start an OSS run now instead of waiting up to an hour for its next scheduled start
  if ($script:startOss) { try { Start-ScheduledTask -TaskName ClaudeOssBot; Write-Log 'Self-work: OSS run started.' } catch { Write-Log "Self-work: could not start the OSS run: $($_.Exception.Message)" } }
}
