# Claude OSS contribution bot - one run.
# Called by Task Scheduler at each IST window start (and a retry 2 h later).
#   -DryRun     : discovery + local triage only, no Claude, no PR
#   -Force      : ignore the "already done this window" check (still never 2 PRs in one window)
#   -Prefetch   : discovery + triage only, saved to queue.json for the next real run (run hourly at :35)
param([switch]$DryRun, [switch]$Force, [switch]$Prefetch, [int]$Chain = 0)   # -Chain: follow-up attempt started by a run whose fix was declined
if ($Prefetch) { $DryRun = [switch]$true }

$ErrorActionPreference = 'Stop'
$Bot = $PSScriptRoot
$utf8 = New-Object System.Text.UTF8Encoding $false
# toolchains installed after the scheduler started (Go, Rust GNU, JDK, Maven, corepack pnpm/yarn) must be visible to this run
$env:Path = @((@([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User'), $env:Path) -join ';').Split(';', [StringSplitOptions]::RemoveEmptyEntries) | Select-Object -Unique) -join ';'
if (-not $env:COREPACK_ENABLE_DOWNLOAD_PROMPT) { $env:COREPACK_ENABLE_DOWNLOAD_PROMPT = '0' }   # corepack must never wait for a keypress
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
$env:GH_PROMPT_DISABLED = '1'
$env:GIT_TERMINAL_PROMPT = '0'

$cfg = Get-Content (Join-Path $Bot 'config.json') -Raw | ConvertFrom-Json
$LogDir = Join-Path $Bot 'logs'; $WorkDir = Join-Path $Bot 'work'; $RunsDir = Join-Path $Bot 'runs'
$StateFile = Join-Path $Bot 'state.json'
foreach ($d in $LogDir, $WorkDir, $RunsDir) { if (-not (Test-Path $d)) { New-Item -ItemType Directory $d | Out-Null } }

# ---------- helpers ----------
function Get-Ist { [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTime]::UtcNow, $cfg.timezone) }

function Write-Log([string]$msg) {
  $line = '{0:yyyy-MM-dd HH:mm:ss} IST  {1}' -f (Get-Ist), $msg
  Add-Content -Path (Join-Path $LogDir 'bot.log') -Value $line -Encoding UTF8
  Write-Host $line
}

# Windows are anchored at 19:00 IST: 19-00, 00-05, 05-10, 10-15, 15-19. IST has no DST.
function Get-Window([datetime]$t) {
  $starts = @($cfg.windowStartHours | ForEach-Object { [int]$_ } | Sort-Object)
  $h = $t.Hour; $startHour = $null
  foreach ($s in $starts) { if ($h -ge $s) { $startHour = $s } }
  if ($null -eq $startHour) { $startHour = $starts[-1]; $day = $t.Date.AddDays(-1) } else { $day = $t.Date }
  $start = $day.AddHours($startHour)
  $idx = [array]::IndexOf($starts, $startHour)
  if ($idx -lt $starts.Count - 1) { $end = $day.AddHours($starts[$idx + 1]) } else { $end = $day.AddDays(1).AddHours($starts[0]) }
  [pscustomobject]@{ Id = $start.ToString('yyyy-MM-dd@HH'); Start = $start; End = $end }
}

function Invoke-Gh {
  $ErrorActionPreference = 'Continue'
  $out = & gh @args 2>$null
  if ($LASTEXITCODE -ne 0) { return $null }
  return ($out -join "`n")
}
# Runs $sb (a Start-Process) with GitHub credentials hidden: an empty GH_CONFIG_DIR leaves gh logged out, and the
# github.com git credential helper is gh, so coders, setup and test processes cannot push or call the API as the owner.
function Invoke-NoCreds([scriptblock]$sb) {
  $keep = @{}; foreach ($k in 'GH_CONFIG_DIR', 'GH_TOKEN', 'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN') { $keep[$k] = [Environment]::GetEnvironmentVariable($k, 'Process'); [Environment]::SetEnvironmentVariable($k, $null, 'Process') }
  $d = Join-Path $env:TEMP 'claude-oss-bot-nogh'; if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }
  $env:GH_CONFIG_DIR = $d
  try { & $sb } finally { foreach ($k in $keep.Keys) { [Environment]::SetEnvironmentVariable($k, $keep[$k], 'Process') } }
}
# A follow-up reply is model output posted under the owner's name: cap it, drop @mentions and off-GitHub links.
function Format-FollowupReply([string]$text) {
  $t = [regex]::Replace($text, '(?<![\w`/])@([A-Za-z0-9][\w-]{0,38})', '$1')
  $t = [regex]::Replace($t, 'https?://(?!(www\.)?github\.com/)[^\s)>\]]+', '(link removed)')
  if ($t.Length -gt 1500) { $t = $t.Substring(0, 1500).TrimEnd() + ' …' }
  return $t
}
# An open PR by someone else that names the issue (#N or issues/N) but is not linked to it, so Test-LinkedPr misses it.
function Test-DuplicatePr([string]$repo, [int]$num) {
  $j = Invoke-GhJson pr list -R $repo --state open --search "$num" --json 'number,title,body,author' --limit 30
  foreach ($pr in @($j)) {
    if ($pr -and [string]$pr.author.login -ne $ghUser -and ("$($pr.title) $($pr.body)" -match "(?i)(#|/issues/)$num\b")) { return $true }
  }
  return $false
}
# After gh repo fork: the fork must really be <owner>/<name> with the upstream as its parent (a name clash makes <name>-1).
function Test-ForkOk([string]$repo, [string]$name) {
  $parent = Invoke-Gh api "repos/$ghUser/$name" --jq .parent.full_name
  return ([string]$parent).Trim() -eq $repo
}
# AI-contribution policy, judged per sentence (hard-wrapped lines are joined first). A sentence bans when it names AI
# and a ban/human-in-the-loop rule; outside dedicated policy files it must also be about contributions, so
# "LLM responses cannot be cached" or "move the cursor" in a README do not reject the repo.
function Get-AiPolicy($docs) {
  $ai = '(?i)(\bAI\b|\bLLMs?\b|chatgpt|copilot|\bclaude\b|\bgemini\b|language models?|machine[- ]generated|(coding|autonomous|AI) agents?|automated (pull requests|PRs|contributions|submissions)|vibe[- ]cod|generated (by|with) (AI|LLMs?|tools?|a model))'
  $ban = '(?i)(not (be )?(accept|welcome|merged|considered|reviewed)|do not accept|don''t accept|prohibit|\bban(ned)?\b|forbid|not allowed|not permitted|do not (submit|use|open|send)|don''t (submit|use|open|send)|(will|are|get|may) (be )?(closed|rejected|ignored)|close[sd]? (them |it |such PRs )?without|must not|may not|cannot|can not|can''t|should not|\breject|disallow|refrain|\bno (AI|LLM)\b|fully automated|without (a )?human|human (oversight|review|sign[- ]?off|in the loop)|human must|requires? (a )?human|(reviewed|approved|signed)( off)? by (a )?human|must be (written|authored|understood|reviewed) by|zero[- ]tolerance|low[- ]effort)'
  $noun = '(?i)(pull requests?|\bPRs?\b|contribution|submission|patch|\bcode\b|changes|commits?\b|issues?\b)'
  $snips = @(); $banned = $false; $why = ''
  foreach ($d in @($docs)) {
    $policyDoc = [string]$d.path -match '(?i)(AI_POLICY|AI\.md|AGENTS\.md|CLAUDE\.md|copilot-instructions|CONTRIBUTING)'
    $flat = ([string]$d.text -replace '\r', '') -split '\n\s*\n|\n(?=\s*([-*+]|\d+\.|#{1,6})\s)'
    foreach ($para in $flat) {
      foreach ($s in ((($para -replace '\s*\n\s*', ' ').Trim()) -split '(?<=[.!?])\s+(?=[A-Z`*_"])')) {
        if ($s -notmatch $ai) { continue }
        if ($snips.Count -lt 8) { $snips += $s.Substring(0, [Math]::Min(300, $s.Length)) }
        if ($s -match $ban -and ($policyDoc -or $s -match $noun) -and -not $banned) { $banned = $true; $why = "$($d.path): $($s.Substring(0, [Math]::Min(160, $s.Length)))" }
      }
    }
  }
  return [pscustomobject]@{ banned = $banned; snips = $snips; why = $why }
}
# Bug-labelled issues: a code fix whose own new test passes without the fix proves nothing (speculative fixes were half
# of Claude's declines). Docs/config-only diffs and fixes with no new test are let through to the reviewer.
function Get-ProofGate($rep, $issue, [string]$path, [string]$base) {
  $ErrorActionPreference = 'Continue'
  if ((@($issue.labels | ForEach-Object { [string]$_.name }) -join ' ') -notmatch '(?i)\bbug\b') { return '' }
  $names = @(& git -C $path diff --name-only "origin/$base...HEAD" 2>$null | Where-Object { $_ })
  if (-not @($names | Where-Object { $_ -notmatch '(?i)\.(md|rst|txt|json|ya?ml|toml|ini|cfg)$' }).Count) { return '' }
  if ($null -ne $rep.failsBeforeFix -and $rep.failsBeforeFix -eq $false) { return 'bug fix whose new test also passes without the fix (failsBeforeFix=false)' }
  return ''
}
# For gh commands that print their success line to stderr (pr close, pr merge): Invoke-Gh returns '' for those.
function Invoke-GhOk {
  $ErrorActionPreference = 'Continue'
  & gh @args 2>$null | Out-Null
  return ($LASTEXITCODE -eq 0)
}
# Comment text that claims the issue ("I'll send a PR", "working on this"); questions and invitations are not claims.
function Test-ClaimText([string]$body) {
  if (-not $body -or (Test-InviteText $body)) { return $false }
  $rx1 = '(?i)((i''?m|i am|we''re|we are|currently|already|been|started|now) (also |actively |already )?work(ing)? on (this|it|a fix)|take (this|it)( on| over)|(assign|assigned) (this |it )?(to )?me\b|can i (take|pick|work)|i''d like to (work|take|try|contribute)|i will (work|take|pick)|i''ll (work|take|pick|submit|open|send)|picking (this|it) up|i am interested in (working|taking)|let me (work on|take this|take it|fix)|^\s*on it\b|\btaking this\b|(pr|pull request|fix) (is )?(incoming|coming( soon)?|on (the|its) way)|i have a (fix|patch) (locally|ready))'
  $rx2 = '(?i)(\bi ?(can|could|would|will|''ll|am happy to|''d be happy to|''m going to|am going to) (open|submit|send|make|create|raise) (a |the )?(pr|pull request|fix)|happy to (open|submit|send|make) (a |the )?(pr|pull request)|(opened|submitted|created) ((a |the )?(pr|pull request)|#\d+))'
  $rx3 = '(?i)(我来|我可以.{0,6}(修|做|处理|提)|我想.{0,4}(修|做|处理|认领)|认领|可以(给|分配给)我|分配给我|修复分支|已.{0,6}(修复|提交|就绪)|提.{0,3}(PR|pr|合并请求)|対応します|担当します|私がやります|PRを(出|作成|送)|修正しました|제가.{0,6}(작업|수정|해볼)|PR.{0,4}(올리|보내|만들)|(puedo|voy a|me gustar[ií]a) (trabajar|tomar|hacer|arreglar)|(posso|vou) (trabalhar|pegar|corrigir|fazer))'
  return [bool]($body -match $rx1 -or $body -match $rx2 -or $body -match $rx3)
}
function Test-InviteText([string]$body) {
  return [bool]($body -match '(?i)(PRs?|pull requests?|contributions?|patch(es)?) (are |is )?(very |always )?welcome|happy to (accept|review|merge|take) (a |the |your )?(PR|pull request|patch|fix|contribution)|would (gladly |happily )?(accept|welcome|review|take) (a |the )?(PR|pull request|patch|fix)|feel free to (open|submit|send|make|take|pick) |open to (a |the )?(PR|pull request)')
}
# Size checks the direct path runs before gh pr create; the batch path needs them too.
function Get-DiffProblems([string]$path, [string]$base) {
  $ErrorActionPreference = 'Continue'
  if (-not ($path -and (Test-Path $path))) { return 'local clone missing' }
  $numstat = & git -C $path diff --numstat "origin/$base...HEAD" 2>$null
  $files = @($numstat | Where-Object { $_ }); $lines = 0; $p = @()
  foreach ($l in $files) { $x = $l -split "`t"; if ($x[0] -ne '-') { $lines += [int]$x[0] + [int]$x[1] } }
  if ($files.Count -eq 0) { $p += 'empty diff' }
  if ($files.Count -gt [int]$cfg.maxChangedFiles) { $p += "too many files ($($files.Count))" }
  if ($lines -gt [int]$cfg.maxDiffLines) { $p += "diff too large ($lines lines)" }
  return $p   # emits each problem; callers wrap in @() (a ,@() return nested the array and made every gate fail)
}
# True if an open or merged PR is linked to / cross-references the issue.
function Test-LinkedPr([string]$repo, [int]$num) {
  $q = 'query($o:String!,$n:String!,$i:Int!){repository(owner:$o,name:$n){issue(number:$i){timelineItems(itemTypes:[CROSS_REFERENCED_EVENT,CONNECTED_EVENT],last:50){nodes{__typename ... on CrossReferencedEvent{source{__typename ... on PullRequest{state}}} ... on ConnectedEvent{subject{__typename ... on PullRequest{state}}}}}}}}'
  $o, $n = $repo.Split('/')
  $j = Invoke-GhJson api graphql -f "query=$q" -f "o=$o" -f "n=$n" -F "i=$num"
  if (-not $j) { Start-Sleep 5; $j = Invoke-GhJson api graphql -f "query=$q" -f "o=$o" -f "n=$n" -F "i=$num" }
  if (-not $j -or $j.errors) { Write-Log "WARN: linked-PR check failed for $repo#$num$(if ($j.errors) { ": $($j.errors[0].message)" }); treating it as linked."; return $true }   # unknown -> be conservative
  foreach ($nd in @($j.data.repository.issue.timelineItems.nodes)) {
    $pr = $nd.source; if (-not $pr) { $pr = $nd.subject }
    if ($pr -and $pr.__typename -eq 'PullRequest' -and $pr.state -in @('OPEN', 'MERGED')) { return $true }
  }
  return $false
}
function Invoke-GhJson { $t = Invoke-Gh @args; if ($t) { try { return ($t | ConvertFrom-Json) } catch { return $null } }; return $null }

function Read-State {
  $s = $null
  foreach ($f in $StateFile, "$StateFile.bak") {
    if (-not $s -and (Test-Path $f)) { try { $s = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Write-Log "WARN: $f unreadable ($($_.Exception.Message)); trying the backup." } }
  }
  if (-not $s) {
    if (Test-Path $StateFile) { Send-Alert 'Bot state unreadable' "state.json and its backup are both unreadable; the bot stopped instead of forgetting its open PRs." '' 'urgent' 'warning'; throw "state.json unreadable" }
    $s = [pscustomobject]@{}
  }
  foreach ($k in 'windows', 'prs', 'attemptedIssues', 'blockedRepos') {
    if (-not ($s.PSObject.Properties.Name -contains $k)) { $s | Add-Member $k @() }
    $s.$k = @($s.$k | Where-Object { $_ -ne $null })
  }
  return $s
}
function Save-State($s) { Write-FileAtomic $StateFile ($s | ConvertTo-Json -Depth 8) }
# Write to a temp file, then swap it in, so a kill mid-write cannot leave a truncated state/pool file.
function Write-FileAtomic([string]$path, [string]$text) {
  $tmp = "$path.tmp"; [IO.File]::WriteAllText($tmp, $text, $utf8)
  if (Test-Path $path) { [IO.File]::Replace($tmp, $path, "$path.bak") } else { [IO.File]::Move($tmp, $path) }
}

# Pacing (spam protection): at most maxOpenPerRepo open bot PRs per repo (maxOpenPerRepoAfterMerge once it merged one
# of ours), repoCooldownHours between PRs to one repo, and a cap on open PRs across other repos of the same owner
# (maxOpenPerUserOwner for people, maxOpenPerOrg for organisations). Returns why a PR to $repo must wait, or ''.
# $queued = repos of fixes already coded but not yet opened (they count as open).
$script:ownerTypes = @{}; $script:agyCost = @{}
function Get-OwnerType([string]$owner) {
  if (-not $script:ownerTypes.ContainsKey($owner)) { $t = Invoke-Gh api "users/$owner" --jq .type; $script:ownerTypes[$owner] = $(if ($t) { ([string]$t).Trim() } else { 'User' }) }
  return $script:ownerTypes[$owner]
}
# PRs opened in the last 2 hours (rolling), for the maxPrsPer2h cap
function Get-RecentPrCount($prs = $null) {
  if ($null -eq $prs) { $prs = @((Read-State).prs) }
  $since = (Get-Ist).AddHours(-2)
  return @($prs | Where-Object { $_.at -and [datetime]::Parse([string]$_.at) -gt $since }).Count
}
function Get-PacingBlock([string]$repo, [string[]]$queued = @(), $prs = $null) {
  if ($null -eq $prs) { $prs = @((Read-State).prs) }
  $mine = @($prs | Where-Object { $_.repo -eq $repo })
  $open = @($mine | Where-Object { $_.state -eq 'OPEN' }).Count + @($queued | Where-Object { $_ -eq $repo }).Count
  $allowed = if (@($mine | Where-Object { $_.state -eq 'MERGED' }).Count) { [int]$cfg.maxOpenPerRepoAfterMerge } else { [int]$cfg.maxOpenPerRepo }
  if ($open -ge $allowed) { return "$open open or queued bot PR(s) in this repo" }
  $last = @($mine | ForEach-Object { [datetime]::Parse([string]$_.at) } | Sort-Object) | Select-Object -Last 1
  if ($last -and $last -gt (Get-Ist).AddHours(-[double]$cfg.repoCooldownHours)) { return "cooldown: last PR to this repo was under $($cfg.repoCooldownHours) h ago" }
  $owner = $repo.Split('/')[0]
  $other = @($prs | Where-Object { $_.state -eq 'OPEN' -and $_.repo -ne $repo -and ([string]$_.repo).Split('/')[0] -eq $owner }).Count + @($queued | Where-Object { $_ -ne $repo -and $_.Split('/')[0] -eq $owner }).Count
  if ($other -gt 0) {
    $ownerMax = if ((Get-OwnerType $owner) -eq 'Organization') { [int]$cfg.maxOpenPerOrg } else { [int]$cfg.maxOpenPerUserOwner }
    if ($other -ge $ownerMax) { return "owner $owner already has $other open or queued bot PR(s) in other repos" }
  }
  return ''
}
# How a repo treats outside contributors: its last 40 closed/merged PRs (120 days) in one GraphQL call, cached for
# velocityCacheDays in velocity-cache.json. Rejects repos that rarely or slowly merge outsiders or sit on a big PR backlog;
# otherwise returns a 0-1 score (merge rate, speed, backlog) that ranks candidates.
function Get-RepoVelocity([string]$repo) {
  $f = Join-Path $Bot 'velocity-cache.json'
  if ($null -eq $script:velCache) { $script:velCache = @{}; if (Test-Path $f) { try { (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $script:velCache[$_.Name] = $_.Value } } catch {} } }
  $c = $script:velCache[$repo]
  if ($c -and [datetime]::Parse([string]$c.at) -gt (Get-Date).AddDays(-[double]$cfg.velocityCacheDays)) { return $c }
  $o, $n = $repo.Split('/')
  $vq = 'query($o:String!,$n:String!){repository(owner:$o,name:$n){openPrs:pullRequests(states:OPEN){totalCount} prs:pullRequests(last:40,states:[MERGED,CLOSED],orderBy:{field:UPDATED_AT,direction:ASC}){nodes{authorAssociation createdAt mergedAt author{__typename}}}}}'
  $vf = Join-Path $RunDir 'vq.json'; [IO.File]::WriteAllText($vf, (@{ query = $vq; variables = @{ o = $o; n = $n } } | ConvertTo-Json -Compress), $utf8)
  $j = Invoke-GhJson api graphql --input $vf
  if (-not $j -or -not $j.data.repository) { return $null }
  $cut = (Get-Date).AddDays(-120)
  $prs = @($j.data.repository.prs.nodes | Where-Object { $_ -and [datetime]::Parse([string]$_.createdAt) -gt $cut })
  $ext = @($prs | Where-Object { $_.author -and [string]$_.author.__typename -ne 'Bot' -and @('NONE', 'FIRST_TIME_CONTRIBUTOR', 'FIRST_TIMER', 'CONTRIBUTOR') -contains [string]$_.authorAssociation })
  $extM = @($ext | Where-Object { $_.mergedAt })
  $allM = @($prs | Where-Object { $_.mergedAt }).Count
  $open = [int]$j.data.repository.openPrs.totalCount
  $days = @($extM | ForEach-Object { ([datetime]::Parse([string]$_.mergedAt) - [datetime]::Parse([string]$_.createdAt)).TotalDays } | Sort-Object)
  $med = if ($days.Count) { [math]::Round([double]$days[[int][math]::Floor(($days.Count - 1) / 2)], 2) } else { $null }
  $rate = ($extM.Count + 0.9) / ($ext.Count + 3)               # smoothed towards 0.3
  $backlog = $open / [math]::Max(0.25, $allM / 4.0)              # months of open PRs at the current merge pace
  $why = ''
  if ($ext.Count -ge 5 -and ($extM.Count / $ext.Count) -lt 0.25) { $why = 'rarely merges outside PRs' }
  elseif ($ext.Count -ge 3 -and $extM.Count -eq 0) { $why = 'never merges outside PRs' }
  elseif ($null -ne $med -and $extM.Count -ge 3 -and $med -gt [double]$cfg.maxMedianMergeDays) { $why = 'slow to merge outside PRs' }
  elseif ($open -ge 10 -and $backlog -gt 3) { $why = 'large open-PR backlog' }
  $speed = if ($null -eq $med) { 0.5 } else { [math]::Exp(-$med / 3) }
  $v = [pscustomobject]@{ at = (Get-Date).ToString('o'); ok = (-not $why); why = $why; score = [math]::Round(0.45 * $rate + 0.35 * $speed + 0.2 * [math]::Max(0, 1 - $backlog / 3), 3)
    ext = $ext.Count; extMerged = $extM.Count; medianDays = $med; open = $open; backlogMonths = [math]::Round($backlog, 1) }
  $script:velCache[$repo] = $v
  try { [IO.File]::WriteAllText($f, ($script:velCache | ConvertTo-Json -Depth 4), $utf8) } catch {}
  return $v
}
# Cheap checks on a coder's tested fix before it costs a Claude review: size by issue size (tests excluded), no lockfile
# churn the issue didn't ask for, and for layout bugs a local-model check that the diff touches the side the issue names.
function Test-FixGate([string]$path, [string]$base, [string]$size, $issue) {
  $ErrorActionPreference = 'Continue'
  $files = @(); $lines = 0; $lock = @()
  foreach ($l in @(& git -C $path diff --numstat "origin/$base...HEAD" 2>$null)) {
    $p = ([string]$l) -split "`t"; if ($p.Count -lt 3) { continue }
    $fn = $p[2]; $a = 0; $d = 0; [void][int]::TryParse($p[0], [ref]$a); [void][int]::TryParse($p[1], [ref]$d)
    if ($fn -match '(^|/)(package-lock\.json|pnpm-lock\.yaml|yarn\.lock|Cargo\.lock|poetry\.lock|uv\.lock|go\.sum|Gemfile\.lock|composer\.lock|Pipfile\.lock)$') { $lock += $fn; continue }
    if ($fn -match '(?i)(^|/)(tests?|__tests__|specs?)/|[._-](test|spec)\.\w+$|(^|/)test_[^/]+$|_test\.go$') { continue }
    $files += $fn; $lines += $a + $d
  }
  $issueText = "$($issue.title)`n$($issue.body)"
  if ($lock.Count -and $issueText -notmatch '(?i)depend|upgrade|bump|version|lock ?file|vulnerab') { return "changes lockfile(s) the issue doesn't ask for: $($lock -join ', ')" }
  $cap = if ($size -eq 'small') { $cfg.gateSmall } else { $cfg.gateMedium }
  if ($lines -gt [int]$cap.lines) { return "$lines changed lines outside tests (limit $($cap.lines) for a $(if ($size) { $size } else { 'unsized' }) issue)" }
  if ($files.Count -gt [int]$cap.files) { return "$($files.Count) non-test files changed (limit $($cap.files))" }
  $diff = (@(& git -C $path diff "origin/$base...HEAD" 2>$null) -join "`n")
  $layout = '(?i)\b(overlap\w*|overflow\w*|padding|margin|z-index|misalign\w*|layout|status ?bar|safe[- ]area|viewport|cut off|hidden (behind|under))\b'
  if (@($files | Where-Object { $_ -match '\.(css|scss|sass|less|styl)$' }).Count -or ($issueText -match $layout -and $diff -match '(?i)\b(padding|margin|inset|z-index|position|top|bottom|left|right)\b')) {
    if ($diff.Length -gt 12000) { $diff = $diff.Substring(0, 12000) }
    $bt = [string]$issue.body; if ($bt.Length -gt 3000) { $bt = $bt.Substring(0, 3000) }
    $ans = Invoke-SmallLlm "You check a proposed fix for a UI or layout bug before it goes to review. Read the issue and the diff. Decide whether the diff changes the SAME element and the SAME side, edge or direction (top/bottom/left/right, start/end, show/hide, bigger/smaller) that the issue describes. Reply as JSON: {`"match`": true|false, `"issueSays`": `"element and side, a few words`", `"diffChanges`": `"element and side, a few words`"}`n`nISSUE: $($issue.title)`n$bt`n`nDIFF:`n$diff"
    try { $jv = $ans | ConvertFrom-Json; if ($jv.match -eq $false) { return "layout fix looks misdirected: the issue is about '$($jv.issueSays)', the diff changes '$($jv.diffChanges)'" } } catch {}
  }
  return ''
}

# One automatic attempt to fix a failing CI check on our open PR: read the failed job logs, let the first available
# coder decide whether our change caused it and fix it, then push to the PR branch. Unrelated failures only alert.
function Invoke-CiFix($p, $fails, [string]$base) {
  $ErrorActionPreference = 'Continue'
  $names = (@($fails | ForEach-Object { if ($_.name) { $_.name } else { $_.context } }) | Select-Object -Unique) -join ', '
  $ids = @($fails | ForEach-Object { if ([string]$(if ($_.detailsUrl) { $_.detailsUrl } else { $_.targetUrl }) -match '/actions/runs/(\d+)') { $Matches[1] } } | Select-Object -Unique | Select-Object -First 2)
  if (-not $ids.Count) { Write-Log "CI failing on $($p.url) ($names) outside GitHub Actions; can't read logs."; Send-Alert "CI failing: $($p.repo)" "Failing: $names (external CI, logs not readable by the bot)." $p.url 'default' 'warning'; return }
  $logs = @(); foreach ($id in $ids) { $t = Invoke-Gh run view $id -R $p.repo --log-failed; if ($t) { $ls = @($t -split "`n"); $logs += ($ls | Select-Object -Last 120) -join "`n" } }
  $logText = ($logs -join "`n----`n"); if ($logText.Length -gt 14000) { $logText = $logText.Substring($logText.Length - 14000) }
  if (-not $logText) { Write-Log "CI failing on $($p.url) ($names); no logs available yet."; return }
  $order = Get-CoderOrder 'small'
  if (-not $order.Count) { Write-Log "CI failing on $($p.url); no coder available to fix it."; return }
  $repoName = $p.repo.Split('/')[1]; $path = Join-Path $WorkDir "ci-$repoName-$(($p.url -split '/')[-1])"
  Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue
  & git clone --quiet --depth 30 --branch $p.branch "https://github.com/$ghUser/$repoName.git" $path 2>$null
  if ($LASTEXITCODE -ne 0) { Write-Log "CI fix: could not clone the PR branch of $($p.url)."; return }
  & git -C $path remote add upstream "https://github.com/$($p.repo).git" 2>$null; & git -C $path fetch --quiet --depth 30 upstream $base 2>$null
  Set-GitIdentity $path
  $lang = Invoke-Gh repo view $p.repo --json primaryLanguage --jq .primaryLanguage.name
  $script:curRepo = $p.repo; $script:curLang = [string]$lang; $script:curSource = 'ci-fix'
  $setup = Invoke-ProjectSetup ([string]$lang) $path (Join-Path $RunDir "ci-setup-$repoName.log")
  $pf = Join-Path $RunDir "ci-fix-$repoName.md"
  [IO.File]::WriteAllText($pf, (Expand-Template 'CI_FIX.md' @{ PR_URL = $p.url; REPO = $p.repo; BRANCH = $p.branch; BASE = $base; CHECKS = $names; LOGS = $logText }) + "`n$setup", $utf8)
  $head0 = & git -C $path rev-parse HEAD 2>$null
  Write-Log "CI fix: $($order[0]) looking at failing checks ($names) on $($p.url)..."
  $null = Invoke-LocalCoder $order[0] $pf $path (Join-Path $RunDir "ci-fix-$repoName.json")
  $r = $null; $rf = Join-Path $path 'BOT_RESULT.json'; if (Test-Path $rf) { try { $r = Get-Content $rf -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}; Remove-Item $rf -Force }
  $newCommits = [int](& git -C $path rev-list --count "$head0..HEAD" 2>$null)
  Add-Ledger @{ ev = 'ci_fix'; repo = $p.repo; url = $p.url; related = ($r.related -eq $true); ok = ($r.ok -eq $true); commits = $newCommits; model = $order[0] }
  if ($r -and $r.related -eq $true -and $r.ok -eq $true -and $newCommits -gt 0) {
    & git -C $path push --quiet origin "HEAD:$($p.branch)" 2>$null
    if ($LASTEXITCODE -eq 0) { Write-Log "CI fix pushed to $($p.url): $($r.summary)"; Send-Alert "CI fix pushed: $($p.repo)" ([string]$r.summary) $p.url 'default' 'wrench' }
    else { Write-Log "CI fix: push to $($p.branch) failed." }
  } elseif ($r -and -not $r.related) {
    Write-Log "CI failure on $($p.url) looks unrelated to our change: $($r.summary)"
    Send-Alert "CI failing (unrelated?): $($p.repo)" "Failing: $names. The coder thinks it isn't caused by this PR: $($r.summary)" $p.url 'default' 'warning'
  } else { Write-Log "CI fix: no fix for $($p.url) ($(if ($r) { $r.summary } else { 'no result' }))."; Send-Alert "CI failing: $($p.repo)" "Failing: $names. The automatic fix didn't work; it may need you." $p.url 'high' 'warning' }
  Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue
}

# Kill switch: a maintainer calling our PRs spam pauses the whole bot (logs/pause.json) until the owner looks.
function Get-BotPause { $f = Join-Path $LogDir 'pause.json'; if (Test-Path $f) { try { $p = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json; if ([datetime]::Parse([string]$p.until) -gt (Get-Date)) { return $p } } catch {} }; return $null }
function Set-BotPause([string]$why, [string]$url) {
  $until = (Get-Date).AddHours([double]$cfg.spamPauseHours)
  [IO.File]::WriteAllText((Join-Path $LogDir 'pause.json'), (@{ until = $until.ToString('o'); why = $why; url = $url } | ConvertTo-Json), $utf8)
  Write-Log "PAUSED until $($until.ToString('ddd HH:mm')): $why ($url). Delete logs\pause.json to resume earlier."
  Send-Alert 'OSS bot PAUSED: needs you' "$why. The bot stops opening PRs until $($until.ToString('ddd HH:mm')). Check the PR, then delete logs\pause.json to resume." $url 'urgent' 'rotating_light'
}
# Coders for one fix: the primary first, then other agy models, then local ones (only if localCodersEnabled or chosen as
# primary). agy models are dropped while the Gemini quota is below its reserve.
function Get-CoderOrder([string]$size) {
  $all = @($cfg.coders | Where-Object { $_ }); $primary = [string]$cfg.primaryCoder
  if (-not ($primary -and $all -contains $primary)) { $primary = '' }
  $rest = @($all | Where-Object { $_ -ne $primary })
  $order = @(@($primary | Where-Object { $_ }) + @($rest | Where-Object { $_ -like 'agy:*' }) + @($rest | Where-Object { $_ -notlike 'agy:*' -and $cfg.localCodersEnabled }))
  # A/B test: when the first coder is one of coderAbVariants, a random variant codes this fix (compare in the ledger)
  $ab = @($cfg.coderAbVariants | Where-Object { $_ })
  if ($ab.Count -gt 1 -and $order.Count -and $ab -contains $order[0]) { $order = @(($ab | Get-Random)) + @($order | Select-Object -Skip 1 | Where-Object { $ab -notcontains $_ }) }
  if (@($order | Where-Object { $_ -like 'agy:*' }).Count) {
    $aq = Get-AgyQuota
    if ($aq -and $aq.paused) { $order = @($order | Where-Object { $_ -notlike 'agy:*' }) }
  }
  return ,$order
}

# Phone alerts via ntfy (https://ntfy.sh): the random topic in ntfy.topic is the only secret; no file = no alerts.
# Alerts carry repo names and PR links only. Failures are ignored: alerts must never stop a run.
function Send-Alert([string]$title, [string]$message, [string]$url = '', [string]$priority = 'default', [string]$tags = '') {
  if ($DryRun -and -not $Prefetch) { return }   # prefetch runs save state (merges, closes, pauses): their alerts must go out
  $tf = Join-Path $Bot 'ntfy.topic'; if (-not (Test-Path $tf)) { return }
  $topic = (Get-Content $tf -Raw).Trim(); if (-not $topic) { return }
  $h = @{ Title = ($title -replace '[^\x20-\x7E]', '?'); Priority = $priority }
  if ($url) { $h.Click = $url }; if ($tags) { $h.Tags = $tags }
  try { Invoke-RestMethod -Uri "https://ntfy.sh/$topic" -Method Post -Headers $h -Body ([Text.Encoding]::UTF8.GetBytes($message)) -ContentType 'text/plain; charset=utf-8' -TimeoutSec 15 | Out-Null } catch {}
}

function Set-WindowOutcome($s, $win, [string]$outcome, [string]$detail) {
  $prev = @($s.windows | Where-Object { $_.id -eq $win.Id })
  $errors = 0; $attempts = 0; if ($prev.Count -gt 0) { $errors = [int]$prev[0].errors; $attempts = [int]$prev[0].attempts }
  if ($outcome -eq 'error') { $errors++; Send-Alert 'OSS bot: run failed' "Error: $detail (window $($win.Id), $errors error(s) so far)." '' 'high' 'warning' }
  if ($outcome -in @('none', 'error')) { $attempts++ }
  $s.windows = @($s.windows | Where-Object { $_.id -ne $win.Id }) + [pscustomobject]@{
    id = $win.Id; outcome = $outcome; detail = $detail; errors = $errors; attempts = $attempts; at = (Get-Ist).ToString('s')
  }
  # keep the last 200 windows
  $s.windows = @($s.windows | Select-Object -Last 200)
  Save-State $s
}

# Headless Claude Code session. The tool allow/deny lists stop accidents (pushing upstream, merging,
# commenting); they are not a sandbox: running a project's tests executes that project's code.
function Invoke-ClaudeSession([string]$promptFile, [string]$runDir, [double]$budget = 0, [string]$model = '') {
  if ($budget -le 0) { $budget = [double]$cfg.claudeMaxBudgetUsd }
  if (-not $model) { $model = [string]$cfg.claudeModel }
  $allowed = 'Read', 'Edit', 'Write', 'Glob', 'Grep', 'Bash(git:*)', 'Bash(gh:*)', 'Bash(python:*)', 'Bash(python3:*)', 'Bash(pip:*)',
    'Bash(.venv/Scripts/python:*)', 'Bash(.venv/Scripts/python.exe:*)', 'Bash(.venv/Scripts/pip:*)', 'Bash(.venv/Scripts/pytest:*)',
    'Bash(pytest:*)', 'Bash(uv:*)', 'Bash(tox:*)', 'Bash(nox:*)', 'Bash(ruff:*)', 'Bash(cd:*)', 'Bash(ls:*)', 'Bash(cat:*)',
    'Bash(head:*)', 'Bash(tail:*)', 'Bash(rg:*)', 'Bash(grep:*)', 'Bash(find:*)', 'Bash(mkdir:*)', 'Bash(pwd)', 'Bash(wc:*)',
    'Bash(npm:*)', 'Bash(npx:*)', 'Bash(node:*)', 'Bash(pnpm:*)', 'Bash(yarn:*)', 'Bash(go:*)', 'Bash(gofmt:*)', 'Bash(cargo:*)', 'Bash(rustc:*)', 'Bash(dotnet:*)', 'Bash(java:*)', 'Bash(mvn:*)', 'Bash(./mvnw:*)', 'Bash(mvnw.cmd:*)', 'Bash(gradle:*)', 'Bash(./gradlew:*)', 'Bash(gradlew.bat:*)', 'Bash(ruby:*)', 'Bash(bundle:*)', 'Bash(rake:*)', 'Bash(gem:*)', 'Bash(php:*)', 'Bash(composer:*)', 'Bash(vendor/bin/phpunit:*)', 'Bash(powershell -NoProfile -File:*)'
  $denied = 'Bash(gh pr create:*)', 'Bash(gh pr merge:*)', 'Bash(gh pr close:*)', 'Bash(gh pr comment:*)', 'Bash(gh pr review:*)',
    'Bash(gh pr edit:*)', 'Bash(gh issue comment:*)', 'Bash(gh issue close:*)', 'Bash(gh issue edit:*)', 'Bash(gh issue create:*)',
    'Bash(gh repo delete:*)', 'Bash(gh repo edit:*)', 'Bash(gh repo archive:*)', 'Bash(gh release:*)', 'Bash(gh secret:*)',
    'Bash(gh auth:*)', 'Bash(gh api -X:*)', 'Bash(gh api --method:*)', 'Bash(git push --force:*)', 'Bash(git push -f:*)',
    'Bash(git push origin:*)', 'Bash(git push upstream:*)', 'Bash(git config --global:*)', 'WebSearch', 'WebFetch',
    'Bash(gh gist:*)', 'Bash(gh workflow:*)', 'Bash(gh variable:*)', 'Bash(gh ssh-key:*)', 'Bash(gh repo create:*)', 'Bash(gh pr ready:*)', 'Bash(git remote set-url:*)'
  # project/local settings only: keeps the RTK hook, drops user-level plugins and connectors (saves ~20k tokens/session)
  $argList = @('-p', '--output-format', 'stream-json', '--verbose', '--no-session-persistence', '--max-budget-usd', ([string]$budget).Replace(',', '.'),
    '--setting-sources', 'project,local', '--strict-mcp-config',
    '--add-dir', "`"$WorkDir`"", '--allowedTools') + ($allowed | ForEach-Object { "`"$_`"" }) + @('--disallowedTools') + ($denied | ForEach-Object { "`"$_`"" })
  if ($model) { $argList += @('--model', $model) }
  # the allow/deny lists match prefixes only; hooks/guard.js reads whole commands (gh api writes, pushes, remotes, key files)
  $guard = Join-Path $runDir 'guard-settings.json'; $env:BOT_BRANCH_PREFIX = [string]$cfg.branchPrefix
  $hookCmd = 'node "' + ((Join-Path $Bot 'hooks\guard.js') -replace '\\', '/') + '"'
  [IO.File]::WriteAllText($guard, (@{ hooks = @{ PreToolUse = @(@{ matcher = 'Bash|Read|Edit|Write|Grep|Glob'; hooks = @(@{ type = 'command'; command = $hookCmd }) }) } } | ConvertTo-Json -Depth 8), $utf8)
  $argList += @('--settings', "`"$guard`"")

  Write-Log 'Starting Claude session...'
  $claudeOut = Join-Path $runDir 'claude.json'; $claudeErr = Join-Path $runDir 'claude.err.txt'; $claudeStream = Join-Path $runDir 'claude.stream.jsonl'
  $wp = $null; $lj = $null; try { $lj = Get-Content (Join-Path $LogDir 'live.json') -Raw | ConvertFrom-Json; $wp = $lj.workPath } catch {}
  Set-Live @{ model = "Claude ($(if ($model) { $model } else { 'default' }))"; role = (Split-Path $promptFile -Leaf); repo = $script:curRepo; workPath = $wp; stream = $claudeStream; started = (Get-Date).ToUniversalTime().ToString('o'); active = $true }
  $proc = Start-Process -FilePath 'claude' -ArgumentList ($argList -join ' ') -WorkingDirectory $Bot -NoNewWindow -PassThru `
    -RedirectStandardInput $promptFile -RedirectStandardOutput $claudeStream -RedirectStandardError $claudeErr
  $done = $proc.WaitForExit([int]$cfg.claudeTimeoutMinutes * 60000)
  if (-not $done) { & taskkill /PID $proc.Id /T /F | Out-Null }
  Complete-Stream $claudeStream $claudeOut
  Set-Live @{ model = 'Claude'; repo = $script:curRepo; workPath = $wp; stream = $claudeStream; active = $false }
  if (-not $done) { Write-Log 'ERROR: Claude session timed out.'; return $false }
  # plan limits only count when the session itself failed (a review of a rate-limit bug mentions "rate limit" too)
  $failed = $true; try { $cj0 = Get-Content $claudeOut -Raw | ConvertFrom-Json; $failed = [bool]$cj0.is_error -or [string]$cj0.subtype -ne 'success' } catch {}
  $limTxt = if ($failed) { ((Get-Content $claudeOut -Raw -ErrorAction SilentlyContinue) + ' ' + (Get-Content $claudeErr -Raw -ErrorAction SilentlyContinue) + ' ' + (Get-Content $claudeStream -Tail 5 -ErrorAction SilentlyContinue | Out-String)) } else { '' }
  if ($failed -and $limTxt -match '(?i)(usage limit|limit reached|hit your limit|rate[_ ]limit(ed)?|out of (extra )?usage|5-hour limit|weekly limit|resets? (at )?\d)') { Set-ClaudeLimit ($Matches[0] + ' ' + ([regex]::Match($limTxt, '(?i)[^"]{0,80}(limit|resets?)[^"]{0,120}').Value)); return $false }
  try {
    $cj = Get-Content $claudeOut -Raw | ConvertFrom-Json
    $u = $cj.usage
    Write-Log ("Claude finished: turns={0} cost=`${1:N2} in={2} out={3} cacheRead={4} cacheWrite={5} error={6}" -f `
        $cj.num_turns, [double]$cj.total_cost_usd, $u.input_tokens, $u.output_tokens, $u.cache_read_input_tokens, $u.cache_creation_input_tokens, $cj.is_error)
  } catch { Write-Log "Claude output not parseable; see $claudeErr" }
  return $true
}

# Local coder: Claude Code harness driven by a local Ollama model (no Anthropic tokens).
function Invoke-AgyCoder([string]$model, [string]$promptFile, [string]$workPath, [string]$outFile) {
  $t0 = Get-Date
  $prompt = (Get-Content $promptFile -Raw -Encoding UTF8) + "`nNever modify files outside this repository, never change global settings, never install system software, and never run git push."
  $pf = "$outFile.prompt.txt"; [IO.File]::WriteAllText($pf, $prompt, $utf8)
  # agy takes the prompt attached to -p (not stdin): pass a pointer to the task file
  $short = "Read the file $pf and carry out the task it describes, exactly."
  $argList = @("-p=`"$short`"", '--model', "`"$model`"", '--mode', 'auto', '--dangerously-skip-permissions', '--output-format', 'stream-json',
    '--print-timeout', "$([int]$cfg.agyTimeoutMinutes)m", '--no-server', '--disable-slash-commands', '--new-project', '--add-dir', "`"$(Split-Path $pf)`"")
  $stream = "$outFile.stream.jsonl"
  $qBefore = Get-AgyQuota -Fresh
  Set-Live @{ model = $model; role = $(if ($script:liveRole) { $script:liveRole } else { 'coder' }); repo = $script:curRepo; workPath = $workPath; stream = $stream; started = (Get-Date).ToUniversalTime().ToString('o'); active = $true }
  $proc = Invoke-NoCreds { Start-Process -FilePath 'agy' -ArgumentList ($argList -join ' ') -WorkingDirectory $workPath -NoNewWindow -PassThru `
    -RedirectStandardOutput $stream -RedirectStandardError "$outFile.err" }
  $null = Wait-CoderProcess $proc $workPath ([double]$cfg.agyTimeoutMinutes + 1) "agy ($model)"
  Complete-Stream $stream $outFile
  Set-Live @{ model = $model; role = $(if ($script:liveRole) { $script:liveRole } else { 'coder' }); repo = $script:curRepo; workPath = $workPath; stream = $stream; active = $false }
  $turns = $null; try { $j = Get-Content $outFile -Raw | ConvertFrom-Json; $turns = $j.num_turns; if ($j.status -ne 'SUCCESS') { Write-Log "agy: $($j.status) $($j.error)"
        if ("$($j.error) $($j.status)" -match '(?i)quota|exhaust|429|rate.?limit|limit (reached|exceeded)|resource_exhausted') { $null = Get-AgyQuota -Fresh } } } catch {}
  # quota cost of this attempt, per window, in percentage points (Helium and Hydrogen share the buckets)
  $qAfter = Get-AgyQuota -Fresh
  if ($qBefore -and $qAfter) {
    foreach ($b in @($qAfter.buckets)) { $b0 = @($qBefore.buckets | Where-Object { $_.window -eq $b.window })[0]
      if ($b0) { $d = [math]::Round(([double]$b0.remaining - [double]$b.remaining) * 100, 2); if ($d -lt 0) { $d = 0 }   # a reset during the attempt
        $script:agyCost[[string]$b.window] = [double]$script:agyCost[[string]$b.window] + $d } } }
  return [pscustomobject]@{ seconds = [int]((Get-Date) - $t0).TotalSeconds; turns = $turns }
}

# Gemini (agy) quota: Helium and Hydrogen share one weekly and one 5-hour limit. Read with `agy usage --json`
# Daily Gemini limit (config agyDailyMaxPct, 0 = off): percentage points of the weekly bucket used since local
# midnight. $start is {date, remaining} from the day's first reading; a weekly reset (remaining goes up) starts afresh.
function Get-AgyDayBudget($start, [double]$remaining, [string]$day, [double]$limitPct) {
  if (-not $start -or [string]$start.date -ne $day -or $remaining -gt [double]$start.remaining) { $start = [pscustomobject]@{ date = $day; remaining = $remaining } }
  $spent = [math]::Round(([double]$start.remaining - $remaining) * 100, 1)
  return [pscustomobject]@{ dayStart = $start; spent = $spent; over = ($limitPct -gt 0 -and $spent -ge $limitPct) }
}

# (cached 5 min in logs/agy-usage.json). Below the reserve (config agyReserveWeeklyPct / agyReserveShortPct),
# agy coders are skipped until the bucket resets, so the bot never drains the user's whole allowance.
# Quota unknown: use a reading under an hour old, else treat agy as paused for 30 min (fail closed, not open).
function Get-AgyQuotaFallback([string]$f, [string]$why) {
  if (Test-Path $f) { try { $c = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json; if ([datetime]::Parse([string]$c.at) -gt (Get-Date).AddMinutes(-60)) { return $c } } catch {} }
  Write-Log "WARN: $why; agy coders paused for 30 min."
  return [pscustomobject]@{ at = (Get-Date).ToString('o'); buckets = @(); paused = $true; until = (Get-Date).AddMinutes(30).ToUniversalTime().ToString('o'); why = $why }
}
function Get-AgyQuota([switch]$Fresh) {
  $f = Join-Path $LogDir 'agy-usage.json'
  if (-not $Fresh -and (Test-Path $f)) { try { $c = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json; if ([datetime]::Parse([string]$c.at) -gt (Get-Date).AddMinutes(-5)) { return $c } } catch {} }
  $ErrorActionPreference = 'Continue'
  $tmp = Join-Path $RunDir 'agy-usage.raw.json'
  $p = Start-Process -FilePath 'agy' -ArgumentList 'usage --json' -NoNewWindow -PassThru -RedirectStandardOutput $tmp -RedirectStandardError "$tmp.err"
  if (-not $p.WaitForExit(45000)) { & taskkill /PID $p.Id /T /F 2>$null | Out-Null; return (Get-AgyQuotaFallback $f 'agy usage timed out') }
  try { $j = Get-Content $tmp -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return (Get-AgyQuotaFallback $f 'agy usage unparsable') }
  $buckets = @(); $paused = $false; $until = $null; $why = ''
  foreach ($g in @($j.command.data.groups)) { foreach ($b in @($g.buckets)) {
      $rem = if ($b.PSObject.Properties.Name -contains 'remaining_fraction' -and $null -ne $b.remaining_fraction) { [double]$b.remaining_fraction } else { 1.0 }
      $weekly = [string]$b.window -match 'week'
      $reserve = ([double]$(if ($weekly) { $cfg.agyReserveWeeklyPct } else { $cfg.agyReserveShortPct })) / 100
      $buckets += [pscustomobject]@{ group = [string]$g.name; window = [string]$b.window; remaining = [math]::Round($rem, 3); reset = [string]$b.reset_time }
      if ($rem -lt $reserve) {
        $paused = $true; $why = "$($b.window) limit at $([int]($rem * 100))% (reserve $([int]($reserve * 100))%)"
        $r = [datetime]::Parse([string]$b.reset_time).ToUniversalTime(); if (-not $until -or $r -gt $until) { $until = $r } } } }
  if (-not $buckets.Count) { return (Get-AgyQuotaFallback $f 'agy usage returned no quota buckets') }
  $prev = $null; if (Test-Path $f) { try { $prev = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
  $wasPaused = [bool]$prev.paused; $dayStart = $null
  $wk = @($buckets | Where-Object { $_.window -match 'week' })[0]
  if ($wk) {
    $db = Get-AgyDayBudget $prev.dayStart ([double]$wk.remaining) ((Get-Ist).ToString('yyyy-MM-dd')) ([double]$cfg.agyDailyMaxPct); $dayStart = $db.dayStart
    if ($db.over -and -not $paused) { $paused = $true; $until = (Get-Date).Date.AddDays(1).ToUniversalTime()
      $why = "daily Gemini limit: $($db.spent) points of the weekly quota used today (limit $($cfg.agyDailyMaxPct))" } }
  if ($paused -and -not $wasPaused) { Send-Alert 'OSS bot: Gemini quota low' "$why. Gemini coders paused until $($until.ToLocalTime().ToString('ddd HH:mm')); the local model codes meanwhile." '' 'default' 'hourglass' }
  $o = [pscustomobject]@{ at = (Get-Date).ToString('o'); buckets = $buckets; paused = $paused; until = $(if ($until) { $until.ToString('o') } else { $null }); why = $why; dayStart = $dayStart }
  try { [IO.File]::WriteAllText($f, ($o | ConvertTo-Json -Depth 4), $utf8) } catch {}
  $hf = Join-Path $LogDir 'agy-usage-history.jsonl'; $hfTmp = "$hf.tmp.$PID"
  try {
    $cut = [datetime]::UtcNow.AddDays(-14)
    $keep = [Collections.Generic.List[string]]::new()
    if (Test-Path $hf) {
      foreach ($ln in [IO.File]::ReadAllLines($hf, $utf8)) {
        if ($ln -match '"at"\s*:\s*"([^"]+)"') {
          $dt = [datetimeoffset]::MinValue
          if ([datetimeoffset]::TryParse($matches[1], [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$dt) -and $dt.UtcDateTime -ge $cut) { $keep.Add($ln) }
        }
      }
    }
    foreach ($b in @($buckets)) { $keep.Add((([ordered]@{ at = $o.at; window = [string]$b.window; remaining = $b.remaining }) | ConvertTo-Json -Compress)) }
    [IO.File]::WriteAllLines($hfTmp, $keep.ToArray(), $utf8)
    if (Test-Path $hf) { [IO.File]::Replace($hfTmp, $hf, [NullString]::Value, $true) } else { [IO.File]::Move($hfTmp, $hf) }
  } catch {} finally {
    if (Test-Path $hfTmp) { Remove-Item $hfTmp -Force -ErrorAction SilentlyContinue }
  }
  return $o
}

# Gemini API (AI Studio key in gemini.key). Returns text or $null. Free tier: use for cheap text jobs only.
function Invoke-Gemini([string]$prompt, [switch]$Json) {
  # gemini.key: the owner's single AI Studio key (first non-comment line). No key rotation: on a 429 the bot waits once,
  # then uses the local model for 10 min (spreading load over several people's keys would circumvent Google's quotas).
  $kf = Join-Path $Bot 'gemini.key'; if (-not (Test-Path $kf) -or -not $cfg.geminiModel) { return $null }
  $key = @(Get-Content $kf -Encoding UTF8 | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -and $_ -notmatch '^#' })[0]; if (-not $key) { return $null }
  $gen = @{ temperature = 0 }; if ($Json) { $gen.responseMimeType = 'application/json' }
  $body = @{ contents = @(@{ parts = @(@{ text = $prompt }) }); generationConfig = $gen } | ConvertTo-Json -Depth 8
  if ($script:geminiCoolUntil -and (Get-Date) -lt $script:geminiCoolUntil) { return $null }   # recently rate-limited: go local
  for ($try = 0; $try -lt 2; $try++) {
    $tg = Get-Date
    try {
      $r = Invoke-RestMethod "https://generativelanguage.googleapis.com/v1beta/models/$($cfg.geminiModel):generateContent" -Method Post `
        -Headers @{ 'x-goog-api-key' = $key } -Body ([Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json' -TimeoutSec 120
      $txt = (@($r.candidates[0].content.parts | Where-Object { -not $_.thought }) | ForEach-Object { $_.text }) -join ''
      Add-ModelLog $cfg.geminiModel (Get-LlmTask $prompt) $prompt $txt ((Get-Date) - $tg).TotalSeconds
      return $txt
    } catch {
      if ([string]$_.Exception.Message -match '429') {
        if ($try -eq 0) { Start-Sleep 15; continue }
        $script:geminiCoolUntil = (Get-Date).AddMinutes(10); Write-Log 'Gemini rate-limited (429); using the local model for 10 min.'
      }
      return $null
    }
  }
  return $null
}

# Small JSON job: Gemini first (free tier), local Ollama model if Gemini is unavailable or rate-limited.
function Invoke-SmallLlm([string]$prompt, [int]$ctx = 16384) {
  $raw = Invoke-Gemini $prompt -Json
  if ($raw) { return $raw }
  try {
    Invoke-RestMethod "$($cfg.ollamaUrl)/api/tags" -TimeoutSec 5 | Out-Null
    $q = @{ model = $cfg.ollamaModel; stream = $false; think = $false; format = 'json'; options = @{ num_ctx = $ctx; temperature = 0 }; messages = @(@{ role = 'user'; content = $prompt }) } | ConvertTo-Json -Depth 5
    $tg = Get-Date
    $txt = (Invoke-RestMethod "$($cfg.ollamaUrl)/api/chat" -Method Post -Body ([Text.Encoding]::UTF8.GetBytes($q)) -ContentType 'application/json' -TimeoutSec 300).message.content
    Add-ModelLog $cfg.ollamaModel (Get-LlmTask $prompt) $prompt $txt ((Get-Date) - $tg).TotalSeconds
    return $txt
  } catch { return $null }
}
# Short label for a small-model prompt, for the dashboard activity feed.
function Get-LlmTask([string]$p) {
  if ($p -match 'Rate this GitHub issue') { 'triage' } elseif ($p -match '(?i)plan|targetFiles') { 'plan' }
  elseif ($p -match '(?i)typo|codespell|spelling') { 'typo vetting' } elseif ($p -match '(?i)lint|finding') { 'lint vetting' } else { 'small job' }
}

function Invoke-LocalCoder([string]$model, [string]$promptFile, [string]$workPath, [string]$outFile, [double]$timeoutMin = 0, [int]$maxTurns = 0) {
  if ($model -like 'agy:*') { return Invoke-AgyCoder $model.Substring(4) $promptFile $workPath $outFile }
  $allowed = 'Read', 'Edit', 'Write', 'Glob', 'Grep', 'Bash(git:*)', 'Bash(python:*)', 'Bash(pip:*)', 'Bash(.venv/Scripts/python:*)',
    'Bash(.venv/Scripts/python.exe:*)', 'Bash(.venv/Scripts/pip:*)', 'Bash(.venv/Scripts/pytest:*)', 'Bash(ls:*)', 'Bash(cat:*)',
    'Bash(head:*)', 'Bash(tail:*)', 'Bash(rg:*)', 'Bash(grep:*)', 'Bash(find:*)', 'Bash(cd:*)', 'Bash(pwd)', 'Bash(npm:*)', 'Bash(npx:*)', 'Bash(node:*)', 'Bash(pnpm:*)', 'Bash(yarn:*)', 'Bash(go:*)', 'Bash(gofmt:*)', 'Bash(cargo:*)', 'Bash(rustc:*)', 'Bash(dotnet:*)', 'Bash(java:*)', 'Bash(mvn:*)', 'Bash(./mvnw:*)', 'Bash(mvnw.cmd:*)', 'Bash(gradle:*)', 'Bash(./gradlew:*)', 'Bash(gradlew.bat:*)', 'Bash(ruby:*)', 'Bash(bundle:*)', 'Bash(rake:*)', 'Bash(gem:*)', 'Bash(php:*)', 'Bash(composer:*)', 'Bash(vendor/bin/phpunit:*)', 'Bash(./.venv/Scripts/python:*)', 'Bash(./.venv/Scripts/python.exe:*)', 'Bash(./.venv/Scripts/pip:*)', 'Bash(./.venv/Scripts/pytest:*)',
    'Bash(.venv\\Scripts\\python:*)', 'Bash(.venv\\Scripts\\python.exe:*)', 'Bash(.venv\\Scripts\\pip:*)', 'Bash(.venv\\Scripts\\pytest:*)', 'Bash(python3:*)', 'Bash(pytest:*)',
    'Bash(mkdir:*)', 'Bash(touch:*)', 'Bash(echo:*)', 'Bash(wc:*)', 'Bash(sort:*)', 'Bash(uniq:*)', 'Bash(diff:*)', 'Bash(sed:*)', 'Bash(awk:*)', 'Bash(which:*)',
    # PowerShell only for this project's own check scripts (self-work); any other powershell command stays refused
    'Bash(powershell -NoProfile -ExecutionPolicy Bypass -File tests/check.ps1:*)', 'Bash(powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/check.ps1:*)',
    'Bash(powershell -NoProfile -ExecutionPolicy Bypass -File tests/unit.ps1:*)', 'Bash(powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/unit.ps1:*)'
  # rtk is denied: on 2026-12-19 a local model ran an rtk command that installed rtk-proxy and rewired ~/.claude/settings.json
  $denied = 'Bash(git push:*)', 'Bash(git remote:*)', 'Bash(git config:*)', 'Bash(gh:*)', 'Bash(rtk:*)', 'Bash(rtk-proxy:*)',
    'Bash(claude:*)', 'Bash(ollama:*)', 'Bash(curl:*)', 'Bash(pwsh:*)', 'Bash(cmd:*)', 'Bash(Remove-Item:*)', 'Bash(rm -rf:*)', 'Bash(xargs:*)', 'Bash(setx:*)', 'Bash(reg:*)',
    'Bash(schtasks:*)', 'Bash(winget:*)', 'WebFetch', 'WebSearch'
  # explicit --settings outranks ~/.claude/settings.json, so a global ANTHROPIC_BASE_URL cannot hijack local sessions
  # --bare exposes only Bash, Edit and Read whatever --tools says (mimo could not create a new test file, and had no Glob/Grep).
  # --safe-mode keeps user hooks, plugins, skills, CLAUDE.md and MCP out like --bare did, but honours --tools (prompt ~4.7k tokens vs ~2.3k).
  # --restricted keeps Read/Grep/Glob/Edit/Write inside the work tree, as --bare did (mimo once spent 20 turns grepping site-packages).
  $argList = @('--safe-mode', '--restricted', '--disable-slash-commands', '--setting-sources', '""', '--strict-mcp-config', '--tools', '"Read,Edit,Write,Glob,Grep,Bash"', '-p', '--output-format', 'stream-json', '--verbose', '--no-session-persistence', '--model', $model, '--max-turns', [string]$(if ($maxTurns -gt 0) { $maxTurns } else { $cfg.localMaxTurns }),
    '--settings', "`"$(Join-Path $Bot 'local-coder-settings.json')`"", '--allowedTools') + ($allowed | ForEach-Object { "`"$_`"" }) +
    @('--disallowedTools') + ($denied | ForEach-Object { "`"$_`"" })
  $saved = @{}; foreach ($k in 'ANTHROPIC_BASE_URL', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_API_KEY', 'CLAUDE_CODE_MAX_OUTPUT_TOKENS', 'MAX_THINKING_TOKENS') { $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process') }
  $env:ANTHROPIC_BASE_URL = $cfg.ollamaUrl; $env:ANTHROPIC_AUTH_TOKEN = 'ollama'; $env:ANTHROPIC_API_KEY = ''
  $env:CLAUDE_CODE_MAX_OUTPUT_TOKENS = '16384'; $env:MAX_THINKING_TOKENS = '0'   # stop runaway thinking loops on small models
  $t0 = Get-Date; $stream = "$outFile.stream.jsonl"
  Set-Live @{ model = $model; role = $(if ($script:liveRole) { $script:liveRole } else { 'coder' }); repo = $script:curRepo; workPath = $workPath; stream = $stream; started = (Get-Date).ToUniversalTime().ToString('o'); active = $true }
  try {
    $proc = Invoke-NoCreds { Start-Process -FilePath 'claude' -ArgumentList ($argList -join ' ') -WorkingDirectory $workPath -NoNewWindow -PassThru `
      -RedirectStandardInput $promptFile -RedirectStandardOutput $stream -RedirectStandardError "$outFile.err" }
  } finally { foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') } }
  $null = Wait-CoderProcess $proc $workPath $(if ($timeoutMin -gt 0) { $timeoutMin } else { [double]$cfg.localCoderTimeoutMinutes }) "Local coder ($model)"
  Complete-Stream $stream $outFile
  Set-Live @{ model = $model; role = $(if ($script:liveRole) { $script:liveRole } else { 'coder' }); repo = $script:curRepo; workPath = $workPath; stream = $stream; active = $false }
  $turns = $null; try { $turns = (Get-Content $outFile -Raw | ConvertFrom-Json).num_turns } catch {}
  return [pscustomobject]@{ seconds = [int]((Get-Date) - $t0).TotalSeconds; turns = $turns }
}

# Only plain test-runner invocations may be re-run by the bot (no shell operators).
function Get-SafeTestCommand($rep) {
  $cmd = ([string]$rep.testsRun).Trim()
  if (-not $cmd -or $cmd -match '[&|;<>`$%^"''()\r\n]|\.\.') { return $null }   # one plain command line, no quoting tricks or path climbing
  $rx = '^(\.venv[\\/](Scripts|bin)[\\/](python(\.exe)?\s+-m\s+pytest|pytest(\.exe)?)|python3?\s+-m\s+pytest|pytest|npm\s+(run\s+)?test|npx\s+(vitest|jest)(\s+run)?|pnpm\s+(run\s+)?test|yarn\s+test|go\s+test|cargo\s+test|dotnet\s+test|(\./)?mvnw(\.cmd)?\s+(-\S+\s+)*test|mvn\s+(-\S+\s+)*test|(\./)?gradlew(\.bat)?\s+(\S+\s+)*test|gradle\s+(\S+\s+)*test|bundle\s+exec\s+(rspec|rake\s+test)|rspec|vendor[\\/]bin[\\/]phpunit|composer\s+test)(\s[\w\s\-./\\:=\[\],@]*)?$'
  if ($cmd -match $rx) { return $cmd } else { return $null }
}

function Invoke-TestCommand([string]$cmd, [string]$path, [string]$outFile) {
  $p = Invoke-NoCreds { Start-Process cmd.exe -ArgumentList "/c $cmd > `"$outFile`" 2>&1" -WorkingDirectory $path -WindowStyle Hidden -PassThru }
  $null = $p.Handle
  if (-not $p.WaitForExit(10 * 60000)) { & taskkill /PID $p.Id /T /F | Out-Null; return [pscustomobject]@{ passed = $false; tail = '[tests timed out after 10 min]' } }
  $tail = (Get-Content $outFile -Tail 80 -ErrorAction SilentlyContinue) -join "`n"
  return [pscustomobject]@{ passed = ($p.ExitCode -eq 0); tail = $tail }
}

function Get-CoderOutcome([string]$path, [string]$lr, [string]$defBranch, [bool]$needTests) {
  $ErrorActionPreference = 'Continue'   # a git error here must not crash the run (PS 5.1 turns native stderr into terminating errors under Stop)
  if (-not (Test-Path (Join-Path $path '.git'))) { return [pscustomobject]@{ ok = $false; rep = $null; commits = 0 } }
  $br0 = Join-Path $path 'BOT_RESULT.json'; if (Test-Path $br0) { Move-Item $br0 $lr -Force }
  $commits = [int](& git -C $path rev-list --count "origin/$defBranch..HEAD" 2>$null)
  $rep = $null; if (Test-Path $lr) { try { $rep = Get-Content $lr -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
  $ok = [bool]($rep -and $rep.ok -eq $true -and $commits -gt 0 -and (-not $needTests -or $rep.testsPassed -eq $true))
  return [pscustomobject]@{ ok = $ok; rep = $rep; commits = $commits }
}

# Minutes a no-commit retry may use: coderRetryMinutes, but never past the run's localBudgetMinutes.
function Get-RetryMinutes {
  $m = if ($null -ne $cfg.coderRetryMinutes) { [double]$cfg.coderRetryMinutes } else { 6 }
  if ($script:runStart) { $m = [Math]::Min($m, [double]$cfg.localBudgetMinutes - ((Get-Date) - $script:runStart).TotalMinutes - 1) }
  return [Math]::Floor($m)
}

# Text appended to the prompt for the no-commit retry. salvage = edits exist uncommitted; nudge = nothing was edited.
function Get-RetryNote([string]$kind, [string[]]$dirty, [string]$stat, [double]$minutes) {
  if ($kind -eq 'salvage') {
    return "PREVIOUS ATTEMPT: you ran out of time or turns before committing. Your edits are still in the working tree, uncommitted:`n``````n$((@($dirty) | Select-Object -First 20) -join "`n")`n$stat`n``````nDo NOT start over and do NOT explore the repository again. Run ``git diff`` to review your own edits, delete scratch or debug files you created that are not part of the fix, run the test command, fix only what still fails, then commit and write BOT_RESULT.json. You have about $([int]$minutes) minutes; if the edits cannot be made to work quickly, write BOT_RESULT.json with ok=false."
  }
  if ($kind -eq 'report') {
    return "PREVIOUS ATTEMPT: your fix is already committed on this branch, but you ran out of turns before writing BOT_RESULT.json. Do NOT redo or explore anything. Run the test command once, then write BOT_RESULT.json (step 7) with the real result. Change code only if the test fails and the fix is obvious. You have about $([int]$minutes) minutes."
  }
  return "PREVIOUS ATTEMPT: you made no edits before the time limit because you kept searching. The planner notes and located code above say where to work. Make your first edit within your next 5 tool calls, then test, commit and write BOT_RESULT.json. You have about $([int]$minutes) minutes. If you really cannot tell how to fix it, write BOT_RESULT.json with ok=false instead of searching further."
}

# One coder model on one task, with one retry: failing tests after a commit -> feed back the test output; no commit at all -> finish the uncommitted edits (or force a first edit).
function Invoke-CoderAttempt([string]$m, [string]$lpf, [string]$path, [string]$lr, [string]$defBranch, [string]$tag, [bool]$needTests) {
  $ErrorActionPreference = 'Continue'   # git stderr must not turn into a terminating error here (the main loop runs under Stop)
  $base = Join-Path $RunDir "local-$tag-$($m -replace '[^\w]','_')"
  $script:agyCost = @{}
  $stat = Invoke-LocalCoder $m $lpf $path "$base.json"
  $o = Get-CoderOutcome $path $lr $defBranch $needTests
  Write-Log "Coder: $m finished in $($stat.seconds)s, $($stat.turns) turns, commits=$($o.commits), ok=$($o.ok)"
  if (-not $o.ok -and $o.commits -gt 0 -and $o.rep -and $cfg.coderRetry) {
    $cmd = Get-SafeTestCommand $o.rep
    if ($cmd) {
      $tr = Invoke-TestCommand $cmd $path "$base.tests.txt"
      if ($tr.passed -and $o.rep.ok -ne $true) { Write-Log "Coder: tests pass on re-run, but $m reported the fix itself as not ok; not overriding." }
      elseif ($tr.passed) {
        $o.rep | Add-Member -Force testsPassed $true; $o.rep | Add-Member -Force ok $true; $o.ok = $true
        Write-Log "Coder: tests actually pass when re-run by the bot ($cmd)."
      } else {
        Write-Log "Coder: tests fail ($cmd); retrying $m once with the failure output."
        $retry = (Get-Content $lpf -Raw -Encoding UTF8) + "`n`nPREVIOUS ATTEMPT: your earlier changes are already committed on this branch, but the tests fail.`nOutput of ``$cmd``:`n``````n$($tr.tail)`n```````nFind the cause and fix the code (never weaken or delete tests), re-run the tests, commit the fix, and write BOT_RESULT.json again."
        $rpf = "$base.retry-prompt.md"; [IO.File]::WriteAllText($rpf, $retry, $utf8)
        Remove-Item $lr -ErrorAction SilentlyContinue
        $stat2 = Invoke-LocalCoder $m $rpf $path "$base.retry.json"
        $o = Get-CoderOutcome $path $lr $defBranch $needTests
        if ($o.ok) { $c2 = Get-SafeTestCommand $o.rep; if ($c2) { $t2 = Invoke-TestCommand $c2 $path "$base.tests2.txt"; if (-not $t2.passed) { $o.ok = $false } } }
        $stat = [pscustomobject]@{ seconds = $stat.seconds + $stat2.seconds; turns = [int]$stat.turns + [int]$stat2.turns }
        Write-Log "Coder: $m retry done, commits=$($o.commits), ok=$($o.ok)"
      }
    }
  }
  # No commit at all. Real mimo failures had edits sitting uncommitted when the turn cap or the timeout hit; starting over on Gemini threw that away.
  # Also: committed but no BOT_RESULT.json (turn cap right after the commit): the work is fine, the bot just has no report to go on.
  if (-not $o.ok -and $cfg.coderRetry -and $m -notlike 'agy:*' -and ($o.commits -eq 0 -or -not $o.rep)) {
    $rm = Get-RetryMinutes
    if ($o.commits -gt 0) { $rm = [Math]::Min($rm, 4) }
    if ($rm -ge 2) {
      $dirty = @(Get-DirtyFiles $path); $kind = if ($o.commits -gt 0) { 'report' } elseif ($dirty.Count) { 'salvage' } else { 'nudge' }
      $dstat = (@(& git -C $path diff --stat HEAD 2>$null) | Select-Object -Last 25) -join "`n"
      Write-Log "Coder: $m $(if ($kind -eq 'report') { 'committed but wrote no BOT_RESULT.json' } else { "made no commit" }) ($kind, $($dirty.Count) changed file(s)); retrying once for up to $rm min."
      $retry = (Get-Content $lpf -Raw -Encoding UTF8) + "`n`n" + (Get-RetryNote $kind $dirty $dstat $rm)
      $rpf = "$base.retry-prompt.md"; [IO.File]::WriteAllText($rpf, $retry, $utf8)
      Remove-Item $lr -ErrorAction SilentlyContinue
      $stat2 = Invoke-LocalCoder $m $rpf $path "$base.retry.json" $rm $(if ($kind -eq 'report') { 12 } elseif ($cfg.coderRetryMaxTurns) { [int]$cfg.coderRetryMaxTurns } else { 25 })
      $o = Get-CoderOutcome $path $lr $defBranch $needTests
      if ($o.ok) { $c2 = Get-SafeTestCommand $o.rep; if ($c2) { $t2 = Invoke-TestCommand $c2 $path "$base.tests2.txt"; if (-not $t2.passed) { $o.ok = $false } } }
      $stat = [pscustomobject]@{ seconds = $stat.seconds + $stat2.seconds; turns = [int]$stat.turns + [int]$stat2.turns }
      Write-Log "Coder: $m $kind retry done, commits=$($o.commits), ok=$($o.ok)"
      Add-Ledger @{ ev = 'coder_retry'; run = $RunId; tag = $tag; model = $m; kind = $kind; ok = [bool]$o.ok; commits = $o.commits; files = $dirty.Count }
    }
  }
  [IO.File]::WriteAllText((Join-Path $RunDir 'local-coder.json'), (@{ model = $m; num_turns = $stat.turns; seconds = $stat.seconds; ok = [bool]$o.ok } | ConvertTo-Json), $utf8)
  if ($script:agyCost.Count) { Write-Log "Gemini quota used by this attempt: $(($script:agyCost.GetEnumerator() | ForEach-Object { "$($_.Key) $($_.Value)%" }) -join ', ')." }
  Add-Ledger @{ ev = 'coder'; run = $RunId; tag = $tag; model = $m; ok = [bool]$o.ok; commits = $o.commits; seconds = $stat.seconds; turns = $stat.turns; repo = $script:curRepo; lang = $script:curLang; source = $script:curSource
    q5h = $script:agyCost['5h']; qWeek = $script:agyCost['weekly'] }
  return $o
}

function Get-SetupText([string]$lang) {
  switch -regex ($lang) {
    '^(JavaScript|TypeScript)$' { return "Install dependencies with the project's package manager: ``npm ci`` (or ``pnpm install`` / ``yarn install`` if that lockfile exists). Run tests with the project's test script, e.g. ``npm test -- <file>`` or ``npx vitest run <file>`` / ``npx jest <file>``." }
    '^Go$' { return "Go modules: ``go build ./...`` downloads dependencies. Run tests for the touched package only, e.g. ``go test ./path/to/pkg/``. Format changed files with ``gofmt -w <file>``." }
    '^Rust$' { return "Cargo: ``cargo build`` fetches dependencies. Run related tests, e.g. ``cargo test <test_name_or_module>``. Format with ``cargo fmt`` only if the project already uses rustfmt." }
    '^(Java|Kotlin)$' { return "Use the build wrapper if present: ``gradlew.bat`` (Gradle) or ``mvnw.cmd`` (Maven), otherwise ``gradle`` / ``mvn``. Run only the related tests, e.g. ``gradlew.bat test --tests <ClassName>`` or ``mvnw.cmd -q test -Dtest=<ClassName>``." }
    '^C#$' { return ".NET: ``dotnet restore`` then ``dotnet build``. Run related tests with ``dotnet test <TestProject> --filter <Name>``." }
    '^Ruby$' { return "Ruby: ``bundle install``. Run related tests with ``bundle exec rspec <spec_file>`` or ``bundle exec rake test TEST=<file>``." }
    '^PHP$' { return "PHP: ``composer install``. Run related tests with ``vendor/bin/phpunit <test_file>``." }
  }
  return "Create a virtual env: ``python -m venv .venv``, then install the project with ``.venv/Scripts/python -m pip install -e .`` plus its test extras or requirements (for example ``-e .[test]`` or ``-r requirements-dev.txt``) and pytest. Run tests with ``.venv/Scripts/python -m pytest <path> -q``."
}

# Results ledger: one JSON line per event (coder attempt, review verdict, PR opened). Summarise with stats.ps1.
function Add-Ledger([hashtable]$e) {
  if (-not $e.ContainsKey('cat') -and $script:curCat) { $e['cat'] = $script:curCat }
  try { $e['at'] = (Get-Ist).ToString('s'); [IO.File]::AppendAllText((Join-Path $Bot 'ledger.jsonl'), (($e | ConvertTo-Json -Compress -Depth 4) + "`n"), $utf8) } catch {}
}

# Dashboard feeds. models.jsonl: every small-model call (prompt + reply, truncated). live.json: the coding session running now.
function Add-ModelLog([string]$model, [string]$task, [string]$prompt, [string]$reply, [double]$seconds) {
  $cut = { param($s, $n) if (-not $s) { '' } elseif ($s.Length -gt $n) { $s.Substring(0, $n) + ' …' } else { $s } }
  $e = [ordered]@{ at = (Get-Date).ToUniversalTime().ToString('o'); model = $model; task = $task; seconds = [math]::Round($seconds, 1)
    repo = $script:curRepo; prompt = (& $cut $prompt 1500); reply = (& $cut $reply 3000) }
  try { [IO.File]::AppendAllText((Join-Path $LogDir 'models.jsonl'), (($e | ConvertTo-Json -Compress -Depth 3) + "`n"), $utf8) } catch {}
}
# Category success estimate, used to search, vet and code the most promising areas first.
# weight = (prior*K + approved reviews + 2*merged PRs) / (K + candidates tried): starts at the prior, learns from results.
# Random draws for Thompson sampling (Marsaglia-Tsang gamma; beta = x/(x+y)).
function Get-GammaSample([double]$k) {
  if ($k -lt 1) { return (Get-GammaSample ($k + 1)) * [math]::Pow((Get-Random -Minimum 1e-12 -Maximum 1.0), 1 / $k) }
  $d = $k - 1 / 3; $c = 1 / [math]::Sqrt(9 * $d)
  while ($true) {
    do { $x = [math]::Sqrt(-2 * [math]::Log((Get-Random -Minimum 1e-12 -Maximum 1.0))) * [math]::Cos(2 * [math]::PI * (Get-Random -Minimum 0.0 -Maximum 1.0)); $v = 1 + $c * $x } while ($v -le 0)
    $v = $v * $v * $v; $u = Get-Random -Minimum 1e-12 -Maximum 1.0
    if ([math]::Log($u) -lt 0.5 * $x * $x + $d - $d * $v + $d * [math]::Log($v)) { return $d * $v }
  }
}
function Get-BetaSample([double]$a, [double]$b) { $x = Get-GammaSample $a; $y = Get-GammaSample $b; return $x / ($x + $y) }

function Get-CategoryWeights {
  $strength = [double]$cfg.categoryPriorStrength; $w = @{}; $stats = @{}   # (PowerShell names ignore case: no $K next to a loop $k)
  foreach ($c in @($cfg.categories) + @([pscustomobject]@{ id = 'general'; name = 'General (language search)'; prior = $cfg.generalPrior })) { $stats[$c.id] = @{ name = $c.name; prior = [double]$c.prior; tried = 0; approved = 0; merged = 0; closed = 0; prs = 0 } }
  foreach ($l in @(Get-Content (Join-Path $Bot 'ledger.jsonl') -ErrorAction SilentlyContinue)) {
    try { $e = $l | ConvertFrom-Json } catch { continue }
    $c = [string]$e.cat; if (-not $c -or -not $stats.ContainsKey($c)) { continue }
    if ($e.ev -eq 'plan') { $stats[$c].tried++ } elseif ($e.ev -eq 'review' -and $e.status -eq 'ready') { $stats[$c].approved++ } elseif ($e.ev -eq 'pr') { $stats[$c].prs++ }
  }
  $repoCat = @{}; foreach ($l in @(Get-Content (Join-Path $Bot 'ledger.jsonl') -ErrorAction SilentlyContinue)) { try { $e = $l | ConvertFrom-Json; if ($e.repo -and $e.cat) { $repoCat[[string]$e.repo] = [string]$e.cat } } catch {} }
  foreach ($p in @((Read-State).prs)) {
    $c = if ($p.cat) { [string]$p.cat } else { $repoCat[[string]$p.repo] }; if (-not $c -or -not $stats.ContainsKey($c)) { continue }
    if ($p.state -eq 'MERGED') { $stats[$c].merged++ } elseif ($p.state -eq 'CLOSED') { $stats[$c].closed++ }
    elseif ($p.state -eq 'OPEN' -and [int]$p.fbCount -eq 0 -and [datetime]::Parse([string]$p.at) -lt (Get-Ist).AddDays(-14)) { $stats[$c].stale = 1 + [int]$stats[$c].stale } }
  # Thompson sampling: Beta(successes, failures) per category from real outcomes (merges; closed and ignored PRs),
  # with small weights for Claude approvals and failed coding attempts. Each run draws once per category, so weaker
  # categories still get turns while evidence is thin; with categoryExploreShare probability the least-tried one goes first.
  foreach ($cid in @($stats.Keys)) {
    $x = $stats[$cid]
    $a = $x.prior * $strength + $x.merged + 0.3 * $x.approved
    $b = (1 - $x.prior) * $strength + $x.closed + 0.5 * [int]$x.stale + 0.15 * [math]::Max(0, $x.tried - $x.approved)
    $x.weight = [math]::Round($a / ($a + $b), 3); $x.draw = [math]::Round((Get-BetaSample $a $b), 3); $w[$cid] = $x.draw }
  if ((Get-Random -Minimum 0.0 -Maximum 1.0) -lt [double]$cfg.categoryExploreShare) {
    $least = @($stats.Keys | Sort-Object { $stats[$_].tried }, { Get-Random })[0]
    $w[$least] = [math]::Min(1.0, [double]$w[$least] + 0.4); $stats[$least].draw = $w[$least]; $stats[$least].explore = $true }
  try { [IO.File]::WriteAllText((Join-Path $LogDir 'categories.json'), ($stats | ConvertTo-Json -Depth 4), $utf8) } catch {}
  return $w
}
# Claude runs on the user's subscription (5-hour and weekly limits): when a limit is hit, pause Claude work until it resets.
function Test-ClaudeAvailable {
  $f = Join-Path $LogDir 'claude-limit.json'
  if (-not (Test-Path $f)) { return $true }
  try { $l = Get-Content $f -Raw | ConvertFrom-Json; if ((Get-Date) -lt [datetime]::Parse([string]$l.until)) { return $false } } catch {}
  Remove-Item $f -ErrorAction SilentlyContinue; return $true
}
function Set-ClaudeLimit([string]$text) {
  $until = (Get-Date).AddMinutes(60)
  if ($text -match '\|(\d{10})\b') { $until = [DateTimeOffset]::FromUnixTimeSeconds([long]$Matches[1]).LocalDateTime }
  elseif ($text -match '(?i)resets?\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)') {
    $h = [int]$Matches[1] % 12; if ($Matches[3] -eq 'pm') { $h += 12 }; $m = if ($Matches[2]) { [int]$Matches[2] } else { 0 }
    $until = (Get-Date).Date.AddHours($h).AddMinutes($m + 2); if ($until -lt (Get-Date)) { $until = $until.AddDays(1) }
  }
  if ($text -match '(?i)weekly') { if ($until -lt (Get-Date).AddHours(6)) { $until = (Get-Date).AddHours(6) } }   # re-check a weekly limit every 6 h at most
  [IO.File]::WriteAllText((Join-Path $LogDir 'claude-limit.json'), (@{ until = $until.ToString('o'); reason = $text.Substring(0, [Math]::Min(300, $text.Length)) } | ConvertTo-Json -Compress), $utf8)
  Write-Log "Claude plan limit reached; Claude reviews paused until $($until.ToString('HH:mm')) (coding continues, fixes queue up)."
  Send-Alert 'OSS bot: Claude limit reached' "Claude reviews paused until $($until.ToString('ddd HH:mm')). Coding continues; fixes queue for review." '' 'default' 'hourglass'
}
# Fix pools between runs: pending.json = tested fixes waiting for a Claude review; ready.json = approved, waiting for a PR slot.
function Read-Pool([string]$name) {
  # Windows PowerShell's ConvertFrom-Json emits a JSON array as ONE object: assign first, then enumerate
  $f = Join-Path $Bot "$name.json"
  if (Test-Path $f) { try { $d = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json; return @($d | ForEach-Object { $_ } | Where-Object { $_ }) } catch {} }
  return @()
}
function Save-Pool([string]$name, $items) { Write-FileAtomic (Join-Path $Bot "$name.json") (ConvertTo-Json @($items) -Depth 8) }
function Get-ReviewsLastHour {
  $cut = (Get-Ist).AddHours(-1); $n = 0
  foreach ($l in @(Get-Content (Join-Path $Bot 'ledger.jsonl') -Tail 300 -ErrorAction SilentlyContinue)) {
    try { $e = $l | ConvertFrom-Json; if ($e.ev -eq 'review_session' -and [datetime]::Parse([string]$e.at) -gt $cut) { $n++ } } catch {}
  }
  return $n
}
function Set-Live([hashtable]$e) {
  try { $e['updated'] = (Get-Date).ToUniversalTime().ToString('o'); [IO.File]::WriteAllText((Join-Path $LogDir 'live.json'), ($e | ConvertTo-Json -Compress -Depth 3), $utf8) } catch {}
}
# Coders stream NDJSON for the live view; the bot itself still reads one final result object, as before.
function Complete-Stream([string]$stream, [string]$outFile) {
  $res = $null
  try {
    foreach ($l in [IO.File]::ReadAllLines($stream)) {
      if ($l -match '^\{"type":"result"' -or $l -match '"total_cost_usd"') { $res = $l }
      elseif ($l -match '^\{"event":"result"') { try { $res = (($l | ConvertFrom-Json).result | ConvertTo-Json -Compress -Depth 8) } catch {} }
    }
  } catch {}
  if ($res) { [IO.File]::WriteAllText($outFile, $res, $utf8) }
}

# Files the coder changed or added in the working tree (setup/build artefacts excluded).
function Get-DirtyFiles([string]$path) {
  return @(& git -C $path status --porcelain 2>$null | Where-Object { $_ -and $_ -notmatch '\.venv|node_modules|BOT_RESULT|__pycache__|\.pytest_cache|\.egg-info|^.. "?(target|bin|obj)/|/(bin|obj)/(Debug|Release)/' })
}

# Waits for a coder process; kills it on timeout, or early if it has not edited anything after noEditAbortMinutes.
function Wait-CoderProcess($proc, [string]$workPath, [double]$timeoutMin, [string]$label) {
  $ErrorActionPreference = 'Continue'
  $head0 = (& git -C $workPath rev-parse HEAD 2>$null); $t0 = Get-Date; $noEdit = if ($script:liveRole -like '*review*') { 0 } else { [double]$cfg.noEditAbortMinutes }   # reviewers never edit
  while (-not $proc.WaitForExit(20000)) {
    $el = ((Get-Date) - $t0).TotalMinutes
    if ($el -gt $timeoutMin) { & taskkill /PID $proc.Id /T /F 2>$null | Out-Null; Write-Log "$label timed out after $timeoutMin min."; return 'timeout' }
    if ($noEdit -gt 0 -and $el -gt $noEdit) {
      $dirty = @(Get-DirtyFiles $workPath)
      $head = (& git -C $workPath rev-parse HEAD 2>$null)
      if ($dirty.Count -eq 0 -and $head -eq $head0) { & taskkill /PID $proc.Id /T /F 2>$null | Out-Null; Write-Log "$label made no edits in $noEdit min; stopped early."; return 'noedit' }
      $noEdit = 0   # progress seen: stop checking
    }
  }
  return 'exited'
}

# Deterministic dependency setup (no LLM): the coder then starts with a working environment. Returns a note for the prompt.
function Invoke-ProjectSetup([string]$lang, [string]$path, [string]$logFile) {
  $ErrorActionPreference = 'Continue'
  $cmds = @()
  switch -regex ($lang) {
    '^(JavaScript|TypeScript)$' {
      # packages come from the shared local cache when possible (--prefer-offline); a stale lockfile falls back to a normal install
      # no lifecycle scripts: a dependency's postinstall would run before any model has looked at the repo
      $npmI = 'npm install --ignore-scripts --no-audit --no-fund --prefer-offline'
      if (Test-Path "$path\package-lock.json") { $cmds += "npm ci --ignore-scripts --no-audit --no-fund --prefer-offline || $npmI" }
      elseif (Test-Path "$path\pnpm-lock.yaml") { $cmds += 'npx --yes pnpm install --ignore-scripts --frozen-lockfile --prefer-offline || npx --yes pnpm install --ignore-scripts --no-frozen-lockfile --prefer-offline' }
      elseif ((Test-Path "$path\yarn.lock") -and ((Test-Path "$path\.yarnrc.yml") -or ((Get-Content "$path\package.json" -Raw -ErrorAction SilentlyContinue) -match '"packageManager"\s*:\s*"yarn@[2-9]'))) { $cmds += 'corepack yarn install --immutable --mode=skip-build || corepack yarn install --mode=skip-build' }
      elseif (Test-Path "$path\yarn.lock") { $cmds += 'npx --yes yarn install --ignore-scripts --frozen-lockfile || npx --yes yarn install --ignore-scripts' }
      elseif (Test-Path "$path\package.json") { $cmds += $npmI } }
    '^Go$' { if (Test-Path "$path\go.mod") { $cmds += 'go mod download' } }
    '^Rust$' { if (Test-Path "$path\Cargo.toml") { $cmds += 'cargo fetch' } }
    '^Python$' {
      $pip = '.venv\Scripts\python -m pip install -q --disable-pip-version-check'
      $cmds += 'python -m venv .venv'
      if ((Test-Path "$path\pyproject.toml") -or (Test-Path "$path\setup.py")) { $cmds += "$pip -e .[test] || $pip -e .[tests] || $pip -e .[dev] || $pip -e ." }
      # PEP 735 [dependency-groups] (uv-style projects keep pytest plugins there; pip installs them from 25.1 on). Missing pytest-asyncio/xdist
      # cost mimo about 12 of its 50 turns on apify-sdk-python#1186.
      $groups = @(); if (Test-Path "$path\pyproject.toml") { $groups = @(Get-PyDependencyGroups ([IO.File]::ReadAllText("$path\pyproject.toml"))) }
      if ($groups.Count) { $cmds += "$pip -U pip"; foreach ($g in $groups) { $cmds += "$pip --group $g" } }
      foreach ($rq in 'requirements-dev.txt', 'requirements-test.txt', 'requirements_dev.txt', 'requirements_test.txt', 'test-requirements.txt', 'dev-requirements.txt', 'requirements\test.txt', 'requirements\dev.txt', 'requirements.txt') {
        if (Test-Path (Join-Path $path $rq)) { $cmds += "$pip -r $rq" } }
      $cmds += "$pip pytest" }
  }
  if ($cmds.Count -eq 0) { return '' }
  # postinstall binary downloads (Electron, browsers) are what time out; tests of these projects don't need them
  foreach ($v in 'ELECTRON_SKIP_BINARY_DOWNLOAD', 'PUPPETEER_SKIP_DOWNLOAD', 'PUPPETEER_SKIP_CHROMIUM_DOWNLOAD', 'PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD', 'HUSKY_SKIP_INSTALL') { Set-Item "Env:$v" '1' }
  $env:CYPRESS_INSTALL_BINARY = '0'; $env:HUSKY = '0'
  $t0 = Get-Date; $done = @(); $failed = @()
  foreach ($c in $cmds) {
    $left = [int]$cfg.setupTimeoutMinutes * 60 - ((Get-Date) - $t0).TotalSeconds; if ($left -lt 20) { $failed += "$c (no time left)"; continue }
    $p = Invoke-NoCreds { Start-Process cmd.exe -ArgumentList "/c $c >> `"$logFile`" 2>&1" -WorkingDirectory $path -WindowStyle Hidden -PassThru }; $null = $p.Handle
    if (-not $p.WaitForExit([int]($left * 1000))) { & taskkill /PID $p.Id /T /F 2>$null | Out-Null; $failed += "$c (timed out)"; continue }
    if ($p.ExitCode -eq 0) { $done += $c } else { $failed += $c }
  }
  Write-Log "Setup ($lang): $($done.Count) ok, $($failed.Count) failed in $([int]((Get-Date) - $t0).TotalSeconds)s."
  $note = "`n   The bot ALREADY ran these setup commands for you (do not repeat them unless they failed):"
  foreach ($c in $done) { $note += "`n   - OK: $c" }; foreach ($c in $failed) { $note += "`n   - FAILED: $c" }
  if ($lang -eq 'Python') { $note += "`n   Run tests with forward slashes, e.g. ``.venv/Scripts/python -m pytest tests/path/test_x.py -q`` (backslash paths fail in this shell)." }
  return $note
}

# True when a GitHub primary-language name ("Python", "C#", "TypeScript") is in config languages (lower-case, # as 'sharp').
function Test-LanguageSupported([string]$name) {
  $k = $name.Trim().ToLowerInvariant() -replace '#', 'sharp'
  return [bool]($k -and (@($cfg.languages | ForEach-Object { ([string]$_).ToLowerInvariant() }) -contains $k))
}

# Names of the PEP 735 [dependency-groups] in a pyproject.toml text that a test run needs (test-ish groups and dev), in install order.
function Get-PyDependencyGroups([string]$toml) {
  $in = $false; $found = @()
  foreach ($l in ($toml -split "`r?`n")) {
    if ($l -match '^\s*\[') { if ($l -match '^\s*\[\s*[A-Za-z]') { $in = ($l -match '^\s*\[\s*dependency-groups\s*\]') }; continue }
    if ($in -and $l -match '^\s*"?([A-Za-z0-9_.-]+)"?\s*=') { $found += $Matches[1] }
  }
  return @('test', 'tests', 'testing', 'dev' | Where-Object { $found -contains $_ })
}

# Issue-picker risk from the text alone (works when no triage model answers), from what got fixes declined or refused on
# 2026-12-20: feature requests, issues blocked on an upstream release, tentative asks, environment-only bugs with no trace.
# $tri (the triage model's JSON, may be $null) adds kind / reproducible / blockedExternally / testableOffline. Returns @{ delta; drop; why }.
function Get-IssueRisk([string]$title, [string]$body, [string]$comments, $tri, [bool]$maintainerWants = $false) {
  $d = 0; $why = @(); $drop = $null; $all = "$title`n$body`n$comments"
  $trace = $body -match '(?i)Traceback \(most recent call last\)|\b\w+(Error|Exception): |panic: |stack trace|at [\w.$<>]+\([\w.]+:\d+\)|steps to reproduce|minimal (repro|example)|expected (behaviou?r|result|output)'
  if ($all -match '(?i)\bblocked (on|by)\b|waiting (for|on) (an? |the )?(upstream|new release|release of)|\buntil\b.{0,80}\b(is|gets|are) (released|merged|published)|\bonce\b.{0,80}\b(is|gets) (released|merged)|\bupstream (bug|issue|fix|change)\b|depends on (https://github\.com/[\w.-]+/[\w.-]+/(issues|pull)/\d+|[\w.-]+/[\w.-]+#\d+)') { $d -= 8; $why += 'blocked upstream' }
  if ($title -match '(?i)^\s*[\[(]?\s*(feature( request)?|feat|fr|enhancement|request|idea|suggestion|proposal|rfc)\s*[\])]?\s*[:\]\-]') { $d -= $(if ($maintainerWants) { 2 } else { 5 }); $why += 'feature request' }
  # an issue that lays out options without a choice made is a design decision (2026-12-20: nitpick#815, go-dsa#254 declined)
  if ($body -match '(?im)^\s*(#+\s*|\*\*|- )?(option|approach|alternative|proposal|solution) ?(\d|[a-c]\b|one|two)|\bpros( and |/| & )cons\b|\b(open|design) question\b|\bor should (it|we|this)\b|\b(two|several|multiple) (options|approaches|ways to (fix|solve))') { $d -= 5; $why += 'design options' }
  if ($title -match '(?i)\b(reduce|remove) (code )?duplicat\w*|\bdedup\w*|\bclean ?up\b|\bsimplif\w*|\bconsolidat\w*|\btidy\b|\bunify\b') { $d -= 4; $why += 'refactor' }
  if ($title -match '(?i)\b(perhaps|maybe|would be (nice|great|cool|good)|could we|should we|consider)\b' -or $body -match '(?i)^\s*(perhaps|maybe)\b') { $d -= 2; $why += 'tentative' }
  if (-not $trace -and $all -match '(?i)\b(fedora|silverblue|ubuntu|debian|arch ?linux|nixos|gnome|kde|plasma|wayland|x11|macos|windows (10|11)|ios|ipados|android|iphone|ipad|safari|steam ?deck|raspberry)\b' -and
      $title -match '(?i)\b(not|won''?t|doesn''?t|can''?t|cannot|fails? to) (work|launch|start|load|open|run)\w*|\b(crash|hang|freez)\w*') { $d -= 4; $why += 'environment-only, no trace' }
  if ($tri) {
    $kind = ([string]$tri.kind).ToLower()
    if ($kind -eq 'question') { $drop = 'a question, not a fix' }
    elseif ($kind -eq 'feature') { $d -= $(if ($maintainerWants) { 2 } else { 5 }); $why += 'triage: feature' }
    if ($tri.blockedExternally -eq $true) { $d -= 10; $why += 'triage: blocked' }
    if ($kind -eq 'bug' -and $tri.reproducible -eq $false) { $d -= 4; $why += 'triage: no repro' }
    if ($tri.testableOffline -eq $false) { $d -= 5; $why += 'triage: not testable here' } elseif ($tri.testableOffline -eq $true) { $d += 2 }
  }
  return @{ delta = $d; drop = $drop; why = ($why -join ', ') }
}

# Per-repo score penalty: recent fixes there declined by the reviewer (status none) or refused by a coder as unfit.
# Their next issues tend to fail the same way (untestable runtime, maintainer-only decisions). 3 points each, at most 8.
function Get-RepoFailPenalty([string]$ledgerFile, [int]$days = 14) {
  $cut = (Get-Ist).AddDays(-$days).ToString('s'); $n = @{}
  foreach ($l in @(Get-Content $ledgerFile -Tail 4000 -ErrorAction SilentlyContinue)) {
    $e = $null; try { $e = $l | ConvertFrom-Json } catch {}
    if (-not $e -or -not $e.repo -or [string]$e.at -lt $cut) { continue }
    if (($e.ev -eq 'review' -and $e.kind -eq 'issue' -and [string]$e.status -eq 'none') -or $e.ev -eq 'coder_refused') { $n[[string]$e.repo] = 1 + [int]$n[[string]$e.repo] }
  }
  $p = @{}; foreach ($k in @($n.Keys)) { $p[$k] = [Math]::Min(8, 3 * $n[$k]) }
  return $p
}

# Identifiers worth searching for in an issue text: `backticked` code, dotted names, snake_case, CamelCase, *Error/*Exception.
function Get-IssueTokens([string]$text, [int]$max = 10) {
  return @([regex]::Matches($text, '`([^`\n]{3,60})`|\b([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+|[a-z][a-z0-9]*_[a-z0-9_]+|[A-Z][a-z0-9]+[A-Z][A-Za-z0-9]+|[A-Za-z]+(?:Error|Exception))\b') |
      ForEach-Object { if ($_.Groups[1].Success) { $_.Groups[1].Value } else { $_.Groups[2].Value } } |
      Where-Object { $_.Length -ge 4 -and $_ -notmatch '^https?|\.(com|org|io)$' -and $_ -notmatch '(?i)^(GitHub|GitLab|TypeScript|JavaScript|VSCode|VS ?Code|PowerShell|MacOS|iOS|Node\.js|Next\.js|Vue\.js|README\.md|CHANGELOG\.md|CONTRIBUTING\.md|e\.g|i\.e|YouTube|LinkedIn|OpenAI|ChatGPT)$' } |
      Select-Object -Unique | Sort-Object { if ($_ -match '_|Error$|Exception$|\(') { 0 } elseif ($_ -match '\.') { 1 } else { 2 } } | Select-Object -First $max)
}

# Deterministic "where to look" for the local coder (no LLM): the planner's files plus the files that mention most of the issue's identifiers,
# as numbered code windows around the hits, capped at $maxChars (~5k tokens). The aim is that the model edits within its first few turns
# instead of wandering (real mimo failures: 37 of 57 tool calls were exploration, then the turn cap hit before any commit).
function Get-LocatedContext([string]$path, [string[]]$files, [string]$text, [int]$maxChars = 20000) {
  $ErrorActionPreference = 'Continue'
  if (-not $path -or -not (Test-Path -LiteralPath $path)) { return '' }
  $root = (Resolve-Path -LiteralPath $path).Path.TrimEnd('\', '/')
  $tokens = @(Get-IssueTokens $text)
  $junk = '(^|/)(node_modules|vendor|dist|build|third_party|\.git|\.venv|venv|site-packages|\.github|__pycache__)/|\.(png|jpe?g|gif|svg|ico|lock|map|zip|pdf|min\.js)$|(package-lock|pnpm-lock)\.'
  $isTest = '(^|/)(tests?|__tests__|spec)/|\.(test|spec)\.[jt]sx?$|(^|/)test_[^/]+\.py$|_test\.(py|go)$'
  $cand = New-Object System.Collections.ArrayList
  foreach ($f in @($files)) {
    $rel = ([string]$f).Trim().Replace('\', '/').TrimStart('.', '/')
    if (-not $rel -or $rel -match '\.\.' -or $rel -match $junk -or $cand -contains $rel) { continue }
    if (Test-Path -LiteralPath (Join-Path $root $rel) -PathType Leaf) { [void]$cand.Add($rel) }
  }
  # other files, ranked by how many different identifiers they mention (code before tests)
  if ($tokens.Count -and (Get-Command rg -ErrorAction SilentlyContinue)) {
    $score = @{}
    foreach ($t in $tokens) {
      foreach ($l in @(& rg -l -F -g '!*.min.*' -g '!*lock*' -g '!*.svg' -g '!*.map' -g '!.venv' -g '!venv' -g '!node_modules' -g '!**/site-packages/**' -g '!vendor' -- $t $root 2>$null | Select-Object -First 40)) {
        $rel = ([string]$l).Replace($root, '').Replace('\', '/').TrimStart('/')
        if ($rel -and $rel -notmatch $junk) { $score[$rel] = 1 + [int]$score[$rel] }
      }
    }
    # a file whose NAME matches an identifier (a rule or module called like the issue says) is a strong hint even if its text never repeats the name
    $names = @(& rg --files -g '!*.min.*' -g '!*lock*' $root 2>$null | ForEach-Object { ([string]$_).Replace($root, '').Replace('\', '/').TrimStart('/') } | Where-Object { $_ -notmatch $junk })
    foreach ($t in ($tokens | Where-Object { $_.Length -ge 5 -and $_ -match '^[\w.-]+$' })) {
      $tn = ($t -replace '[-_.]', '').ToLowerInvariant()
      foreach ($rel in @($names | Where-Object { (([IO.Path]::GetFileNameWithoutExtension($_)) -replace '[-_.]', '').ToLowerInvariant() -eq $tn } | Select-Object -First 3)) { $score[$rel] = 2 + [int]$score[$rel] }
    }
    # source first, then tests; docs/config are only used when the planner names them
    $rank = @($score.GetEnumerator() | Where-Object { $_.Key -notmatch '\.(md|txt|rst|json|ya?ml|toml|ini|cfg|csv)$' } |
      Sort-Object @{ Expression = { [int]($_.Key -match $isTest) } }, @{ Expression = { $_.Value }; Descending = $true }, @{ Expression = { $_.Key } } | ForEach-Object { $_.Key })
    foreach ($rel in ($rank | Select-Object -First 3)) { if (-not ($cand -contains $rel)) { [void]$cand.Add($rel) } }
  }
  if (-not $cand.Count) { return '' }
  $perFile = [int]($maxChars / [Math]::Min(4, $cand.Count)); $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append("LOCATED CODE (found by the bot with a text search for names in the issue; line numbers are exact, so edit these spots directly and read more only if you must):`n")
  foreach ($rel in ($cand | Select-Object -First 4)) {
    $full = Join-Path $root $rel
    if ((Get-Item -LiteralPath $full).Length -gt 400000) { continue }
    $lines = @(Get-Content -LiteralPath $full -Encoding UTF8 -ErrorAction SilentlyContinue)
    if (-not $lines.Count) { continue }
    $hit = @(); for ($i = 0; $i -lt $lines.Count; $i++) { foreach ($t in $tokens) { if ($lines[$i].Contains($t)) { $hit += $i; break } } }
    $keep = New-Object System.Collections.Generic.SortedSet[int]
    if ($hit.Count) { foreach ($h in ($hit | Select-Object -First 4)) { for ($j = [Math]::Max(0, $h - 10); $j -le [Math]::Min($lines.Count - 1, $h + 14); $j++) { [void]$keep.Add($j) } } }
    else { for ($i = 0; $i -lt $lines.Count -and $keep.Count -lt 60; $i++) { if ($lines[$i] -match '^\s*(def|class|function|func|fn|export|public|private|protected|interface|type|impl|async)\b') { [void]$keep.Add($i) } } }   # no hit: outline
    if (-not $keep.Count) { continue }
    $part = New-Object System.Text.StringBuilder; [void]$part.Append("--- $rel ($($lines.Count) lines)$(if (-not $hit.Count) { ' - outline only' })`n"); $prev = -2
    foreach ($j in $keep) {
      if ($j -gt $prev + 1 -and $prev -ge 0) { [void]$part.Append("      ...`n") }
      $ln = [string]$lines[$j]; if ($ln.Length -gt 200) { $ln = $ln.Substring(0, 200) + ' [...]' }
      [void]$part.Append(("{0,5}| {1}`n" -f ($j + 1), $ln)); $prev = $j
      if ($part.Length -gt $perFile) { [void]$part.Append("      [...cut]`n"); break }
    }
    if ($sb.Length + $part.Length -gt $maxChars + 400) { break }
    [void]$sb.Append($part.ToString())
  }
  if ($sb.Length -lt 220) { return '' }
  return $sb.ToString().TrimEnd()
}

# Free planning pass (Gemini, Ollama fallback): repo tree + ripgrep hits for names in the issue -> where/what to change.
function Get-FixPlan($cand, [string]$body, [string]$path) {
  $ErrorActionPreference = 'Continue'
  $files = @(& git -C $path ls-files 2>$null | Where-Object { $_ -notmatch '(^|/)(node_modules|vendor|dist|build|third_party|\.github)/|\.(png|jpg|gif|svg|ico|lock|min\.js)$' })
  $tokens = @(Get-IssueTokens "$($cand.title)`n$body")
  $hits = @()
  foreach ($t in $tokens) { $hits += @(& rg -n -F --max-count 2 --max-columns 200 -g '!*.min.*' -g '!*lock*' -g '!*.svg' -g '!.venv' -g '!venv' -g '!node_modules' -g '!**/site-packages/**' -- $t $path 2>$null | Select-Object -First 4 | ForEach-Object { $_.Replace("$path\", '').Replace("$path/", '') }) }
  $hitDirs = @($hits | ForEach-Object { $h = ($_ -split ':')[0].Replace('\', '/'); if ($h -match '/') { $h.Substring(0, $h.LastIndexOf('/')) } else { '' } } | Select-Object -Unique)
  $ranked = $files | Sort-Object { $d = if ($_ -match '/') { $_.Substring(0, $_.LastIndexOf('/')) } else { '' }
    if ($hitDirs -contains $d) { 0 } elseif ($_ -match '^(src|lib|pkg|app|internal|cmd|crates|packages)/') { 1 } elseif ($_ -match '(^|/)(docs?|examples?|benchmarks?|tests?|fixtures?|\.github)/') { 3 } else { 2 } }, { $_ }
  $tree = (@($ranked | Select-Object -First 600) -join "`n") + $(if ($files.Count -gt 600) { "`n... ($($files.Count - 600) more files not shown)" } else { '' })
  $b = $body; if ($b.Length -gt 5000) { $b = $b.Substring(0, 5000) }
  $prompt = "You are planning a SMALL bug fix in the GitHub repo $($cand.repo) (language: $($cand.language)). A junior coding model will implement your plan, so be concrete.`nIssue #$($cand.issue): $($cand.title)`n---`n$b`n---`nRepository files (partial):`n$tree`n`nCode search hits for names in the issue (file:line:text):`n$(($hits | Select-Object -First 40) -join "`n")`n`nReply as JSON only: {`"feasible`": true|false (false if it needs a design decision, more than ~3 files / ~150 changed lines, special hardware/services, or the issue is unclear), `"reason`": `"one sentence`", `"targetFiles`": [`"path`"], `"rootCause`": `"2 sentences`", `"editPlan`": `"numbered concrete steps naming functions`", `"testCmd`": `"one plain test command for the related tests only, no && or pipes`", `"estChangedLines`": number}"
  $raw = Invoke-SmallLlm $prompt 24576
  if (-not $raw) { return $null }
  try { return ($raw | ConvertFrom-Json) } catch { return $null }
}

# Error-class static analysis per language (never style): Python ruff, Go vet, TypeScript tsc. Returns @{tool; finds=[{file,line,code,msg}]} or $null.
function Invoke-Capture([string]$cmd, [string]$path, [string]$outFile, [int]$minutes) {
  $p = Invoke-NoCreds { Start-Process cmd.exe -ArgumentList "/c $cmd > `"$outFile`" 2>&1" -WorkingDirectory $path -WindowStyle Hidden -PassThru }; $null = $p.Handle
  if (-not $p.WaitForExit($minutes * 60000)) { & taskkill /PID $p.Id /T /F 2>$null | Out-Null; return $null }
  return @(Get-Content $outFile -ErrorAction SilentlyContinue)
}
function Get-LintFindings([string]$lang, [string]$path, [string]$logBase) {
  $ErrorActionPreference = 'Continue'
  $skipDir = '(^|[\\/])(tests?|docs?|examples?|vendor|third_party|_vendor|build|dist|migrations|notebooks|benchmarks|node_modules|testdata|fixtures|__tests__|e2e)[\\/]|(_test\.go|\.test\.tsx?|\.spec\.tsx?|\.d\.ts)$'
  $finds = @()
  switch -regex ($lang) {
    '^Python$' {
      $rules = 'F821,F811,F632,F601,F702,F704,F706,F707,PLE'   # undefined names, redefinitions, `is` with literals, dup keys, misplaced statements, pylint errors
      $raw = & python -m ruff check $path --select $rules --output-format json --no-cache --exit-zero `
        --extend-exclude 'tests,test,docs,examples,example,vendor,third_party,_vendor,build,dist,migrations,notebooks,benchmarks' 2>$null
      try { foreach ($f in @(($raw -join "`n") | ConvertFrom-Json)) { $finds += [pscustomobject]@{ file = $f.filename.Replace($path + '\', ''); line = $f.location.row; code = $f.code; msg = $f.message } } } catch {}
      return [pscustomobject]@{ tool = 'ruff'; finds = $finds } }
    '^Go$' {
      if (-not (Test-Path "$path\go.mod")) { return $null }
      $out = Invoke-Capture 'go vet ./...' $path "$logBase.govet.txt" 6
      if ($null -eq $out) { return $null }
      foreach ($l in $out) {
        if ($l -match '^(?<f>[^\s#][^:]*\.go):(?<n>\d+)(:\d+)?: (?<m>.+)$' -and $l -notmatch '(?i)could not import|cannot find|build constraint|undefined: |cgo|no required module|missing go.sum') {
          $finds += [pscustomobject]@{ file = $Matches.f.TrimStart('.', '\', '/'); line = [int]$Matches.n; code = 'govet'; msg = $Matches.m } } }
      return [pscustomobject]@{ tool = 'go vet'; finds = @($finds | Where-Object { $_.file -notmatch $skipDir }) } }
    '^TypeScript$' {
      if (-not (Test-Path "$path\tsconfig.json") -or -not (Test-Path "$path\package-lock.json")) { return $null }
      $null = Invoke-Capture 'npm ci --ignore-scripts --no-audit --no-fund' $path "$logBase.npm.txt" 6
      if (-not (Test-Path "$path\node_modules\typescript")) { return $null }
      $out = Invoke-Capture 'npx --no-install tsc --noEmit --pretty false -p tsconfig.json' $path "$logBase.tsc.txt" 6
      if ($null -eq $out) { return $null }
      # codes that usually mean "environment/config", not a code defect
      $envCodes = 'TS2307|TS2304|TS7016|TS2688|TS2305|TS2614|TS2724|TS6053|TS5023|TS5083|TS18003|TS2792|TS2580|TS2503|TS2875|TS5110|TS5095|TS1259|TS2732|TS7026'
      foreach ($l in $out) {
        if ($l -match '^(?<f>[^(]+)\((?<n>\d+),\d+\): error (?<c>TS\d+): (?<m>.+)$' -and $Matches.c -notmatch "^($envCodes)$") {
          $finds += [pscustomobject]@{ file = $Matches.f; line = [int]$Matches.n; code = $Matches.c; msg = $Matches.m } } }
      # many errors = a broken/partial build environment, not real bugs: caller rejects counts above the max
      return [pscustomobject]@{ tool = 'tsc'; finds = @($finds | Where-Object { $_.file -notmatch $skipDir }) } }
  }
  return $null
}

# Returns a non-default target branch (develop/next/canary) explicitly required for PRs in CONTRIBUTING*.
function Get-ContributingTargetBranch([string]$path, [string]$defaultBranch = '') {
  if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Container)) { return '' }
  $def = $defaultBranch.Trim().ToLowerInvariant()
  $tbRx = '(?i)\b(?:base\s+(?:your\s+|the\s+|a\s+)?(?:pr|pull\s+request|branch)\s+on|based?\s+on|branch(?:ed)?\s+off|merge[d]?\s+into|push(?:ed)?\s+into|submit(?:ted)?\s+(?:to|into|against)|direct(?:ed)?\s+to|send\s+(?:your\s+|all\s+)?(?:pr|pull\s+request)s?\s+(?:to|into|against)|(?:open|file|create|make)(?:ed)?\s+(?:a\s+|your\s+|the\s+|all\s+)?(?:pr|pull\s+request)s?\s+(?:against|to|into)|(?:pr|pull\s+request)s?\s+(?:should\s+|must\s+|are\s+)?(?:be\s+|go\s+)?(?:against|to|into|target(?:ed)?(?:\s+at)?|based?\s+on)|target(?:ed)?(?:\s+(?:at|to|on))?|(?:base|target|default\s+pr|pr\s+target)\s+branch(?:\s*[:=]|\s+is)|(?:base|target)\s*[:=]|(?:against|rebase[d]?\s+(?:on|onto|against)))\s+(?:the\s+)?(?:branch\s+)?[`''"]?(?:origin/)?(develop|next|canary)\b(?!\s+(?:release|version|major|minor|patch|step|section|page|item|line|day|week|month|year|stable|milestone|build|run|time|part|feature|update|cycle)\b)'
  $negBefore = '(?i)\b(?:do\s+not|don[''\u2019]t|never|avoid|cannot|can[''\u2019]t|should\s+not|shouldn[''\u2019]t|must\s+not|mustn[''\u2019]t|no\s+longer|not|instead\s+of|rather\s+than|deprecated|obsolete|retired|archived|removed|frozen|read-?only)\b'
  $negAfter = '(?i)\b(?:is\s+(?:deprecated|obsolete|retired|archived|frozen|read-?only|no\s+longer)|are\s+(?:deprecated|obsolete|retired|archived)|will\s+be\s+(?:closed|rejected|ignored)|only\s+(?:used\s+)?for\s+(?:v\d|major|release|beta|alpha|ci|deploy|publish))\b'
  foreach ($cf in 'CONTRIBUTING.md', 'CONTRIBUTING.rst', 'CONTRIBUTING.txt', 'CONTRIBUTING', '.github/CONTRIBUTING.md', 'docs/CONTRIBUTING.md') {
    $fp = Join-Path $path $cf
    if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { continue }
    foreach ($raw in ([IO.File]::ReadAllText($fp) -split '(?:[!?;]|\.(?=\s|$)|\r?\n\s*\r?\n|\r?\n(?=\s*(?:[-*+#]|\d+\.)))')) {
      $clause = ($raw -replace '\s+', ' ').Trim(); if (-not $clause) { continue }
      foreach ($m in [regex]::Matches($clause, $tbRx)) {
        $bn = $m.Groups[1].Value.ToLowerInvariant(); if ($bn -eq $def) { continue }
        $before = $clause.Substring(0, $m.Index); $after = $clause.Substring($m.Index + $m.Length)
        if ($before -match $negBefore -or $m.Value -match $negBefore -or $after -match $negAfter) { continue }
        return $bn
      }
    }
  }
  return ''
}

# Repo convention sniffer and style card: returns at most 10 lines built from the local clone and gh.
function Get-RepoConventions([string]$path, [string]$repo = '', [string]$defaultBranch = '') {
  $ErrorActionPreference = 'Continue'
  $lines = @()
  if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Container)) { return 'Default branch: unknown' }
  $def = $defaultBranch.Trim()
  if (-not $def) {
    $rhead = (& git -C $path symbolic-ref --short refs/remotes/origin/HEAD 2>$null | Out-String).Trim()
    if ($rhead -match '^origin/(.+)$') { $def = $Matches[1] }
    else {
      $cur = (& git -C $path rev-parse --abbrev-ref HEAD 2>$null | Out-String).Trim()
      $def = if ($cur -and $cur -ne 'HEAD') { $cur } else { 'unknown' }
    }
  }
  $altBranch = Get-ContributingTargetBranch $path $def
  $lines += if ($altBranch) { "Default branch: $def; CONTRIBUTING targets non-default branch: $altBranch" } else { "Default branch: $def" }
  $subjects = @(& git -C $path log -n 30 --format=%s 2>$null | Where-Object { $_ })
  $total = $subjects.Count
  $conv = @($subjects | Where-Object { $_ -match '^\w+(\(.+\))?!?: ' }).Count
  if ($total -gt 0) {
    $pct = [math]::Round(100 * $conv / $total)
    $lines += "Conventional Commits: $conv/$total ($pct%)$(if ($conv * 2 -gt $total) { ' - follow style' })"
  } else { $lines += 'Conventional Commits: 0/0 (no commits)' }
  $rawMsgs = (@(& git -C $path log -n 30 --format=%B%x1e 2>$null) -join "`n")
  $commits = @($rawMsgs -split [char]0x1e | Where-Object { $_.Trim() })
  $dco = @($commits | Where-Object { $_ -match '(?im)^Signed-off-by:\s+\S' }).Count
  $lines += if ($dco -gt 0) { "DCO: Signed-off-by in $dco/$($commits.Count) recent commit(s)" } else { 'DCO: no Signed-off-by in recent commits' }
  $tools = @()
  if (Test-Path -LiteralPath (Join-Path $path '.changeset') -PathType Container) { $tools += '.changeset/' }
  foreach ($td in 'newsfragments', 'changelog.d') { if (Test-Path -LiteralPath (Join-Path $path $td) -PathType Container) { $tools += "towncrier ($td/)" } }
  $pp = Join-Path $path 'pyproject.toml'
  if ((Test-Path -LiteralPath $pp -PathType Leaf) -and ([IO.File]::ReadAllText($pp) -match '(?im)^\s*\[tool\.towncrier\b')) { $tools += 'towncrier ([tool.towncrier])' }
  $cl = Join-Path $path 'CHANGELOG.md'
  if ((Test-Path -LiteralPath $cl -PathType Leaf) -and ([IO.File]::ReadAllText($cl) -match '(?im)^#+\s*\[?unreleased\]?\b')) { $tools += 'CHANGELOG.md (Unreleased)' }
  $lines += if ($tools.Count) { "Changelog: $($tools -join ', ')" } else { 'Changelog: none detected' }
  $spec = 0; $test = 0; $testPy = 0
  foreach ($f in @(& git -C $path ls-files 2>$null | Where-Object { $_ })) {
    $fn = ([string]$f).Replace('\', '/')
    if ($fn -match '(?i)\.spec\.[^/]+$') { $spec++ }
    elseif ($fn -match '(?i)\.test\.[^/]+$') { $test++ }
    elseif ($fn -match '(?i)(^|/)test_[^/]+\.py$') { $testPy++ }
  }
  $tn = @(@(@{ n = '*.spec.*'; c = $spec }, @{ n = '*.test.*'; c = $test }, @{ n = 'test_*.py'; c = $testPy }) | Where-Object { $_.c -gt 0 } | Sort-Object { -$_.c } | ForEach-Object { "$($_.n) ($($_.c))" })
  $lines += if ($tn.Count) { "Tests: $($tn -join ', ')" } else { 'Tests: none matched' }
  $prTitles = @()
  if ($repo -and $repo -match '^[^/\s]+/[^/\s]+$' -and (Get-Command Invoke-GhJson -ErrorAction SilentlyContinue)) {
    $prs = Invoke-GhJson pr list -R $repo --state merged --limit 5 --json title
    foreach ($p in @($prs | ForEach-Object { $_ } | Where-Object { $_ -and $_.title })) {
      $pt = (([string]$p.title) -replace '\s+', ' ').Trim()
      if ($pt.Length -gt 100) { $pt = $pt.Substring(0, 97) + '...' }
      if ($pt) { $prTitles += $pt }
    }
  }
  if ($prTitles.Count) { foreach ($pt in ($prTitles | Select-Object -First 5)) { $lines += "Recent PR: $pt" } }
  else { $lines += 'Recent merged PRs: none' }
  return ((@($lines | Select-Object -First 10)) -join "`n")
}

# Ensures PR titles use Conventional Commits style when most recent commits in the style card do.
function Format-ConventionalTitle([string]$title, [string]$conventions, [string]$kind = 'issue') {
  $t = $title.Trim()
  if (-not $t -or $t -match '^\w+(\(.+\))?!?: ') { return $t }
  if ($conventions -notmatch '(?m)^Conventional Commits:\s*(\d+)/(\d+)\b' -or [int]$Matches[2] -eq 0 -or ([int]$Matches[1] * 2) -le [int]$Matches[2]) { return $t }
  $pfx = if ($kind -eq 'typo') { 'docs' }
    elseif ($t -match '(?i)^fix(?:es|ed|ing)?\b') { 'fix' }
    elseif ($t -match '(?i)^(?:docs?|documentation|readme|typo)\b') { 'docs' }
    elseif ($t -match '(?i)^(?:refactor|clean\s*up)\b') { 'refactor' }
    elseif ($t -match '(?i)^(?:chore|bump)\b') { 'chore' }
    elseif ($t -match '(?i)\b(?:crash(?:es|ed|ing)?|fail(?:s|ed|ing|ure|ures)?|break(?:s|ing)?|broke(?:n)?|bug|error(?:s)?|exception(?:s)?|panic(?:s|ked)?|hang(?:s|ing)?|leak(?:s|ed|ing)?|corrupt(?:s|ed|ing)?|incorrect|wrong|invalid|regression)\b') { 'fix' }
    elseif ($t -match '(?i)^(?:tests?|specs?)\b') { 'test' }
    elseif ($t -match '(?i)^(?:feat|feature|add|support|implement)\b') { 'feat' }
    else { 'fix' }
  $strip = switch ($pfx) {
    'fix' { '^fix(?:es|ed|ing)?\s+' }; 'docs' { '^docs?\s+(?:for\s+)?' }; 'test' { '^(?:tests?|specs?)\s+(?:for\s+)?' }
    'refactor' { '^(?:refactor|clean\s*up)\s+' }; 'feat' { '^(?:feat|feature)\s+' }; 'chore' { '^chore\s+' }
  }
  if ($strip -and $t -match "(?i)$strip(.+)$") { $t = $Matches[1] }
  if ($t -cmatch '^[A-Z][a-z]') { $t = $t.Substring(0, 1).ToLowerInvariant() + $t.Substring(1) }
  return "${pfx}: $t"
}

function Expand-Template([string]$name, [hashtable]$vars) {
  $t = Get-Content (Join-Path $Bot $name) -Raw -Encoding UTF8
  foreach ($k in $vars.Keys) { $t = $t.Replace("{{$k}}", [string]$vars[$k]) }
  return $t
}

# ---------- single-instance lock ----------
$mutex = New-Object System.Threading.Mutex($false, 'Global\ClaudeOssBot')
# a chained attempt waits for the run that started it to release the lock
if ($Chain -gt 0) { Start-Sleep 45 }
# a scheduled real run waits out a prefetch dry run (its task limit is 20 min): on 2026-12-20 a slow 13:35 prefetch made the 14:00 run exit;
# a dry run never waits. A holder that was killed leaves the mutex abandoned: that still means we own it.
$lockWaitMs = if ($Chain -gt 0) { 600000 } elseif ($DryRun) { 0 } else { 22 * 60000 }
$gotLock = $false; try { $gotLock = $mutex.WaitOne($lockWaitMs) } catch [System.Threading.AbandonedMutexException] { $gotLock = $true }
if (-not $gotLock) { Write-Log 'Another run is in progress; exiting.'; exit 0 }
$script:progress = $false   # set when this run tried a candidate, reviewed or opened a PR: then the next run starts right away

try {
  $now = Get-Ist
  $runStart = Get-Date
  $win = Get-Window $now
  $state = Read-State
  $runId = $now.ToString('yyyyMMdd-HHmmss')
  $RunDir = Join-Path $RunsDir $runId; New-Item -ItemType Directory $RunDir | Out-Null
  Write-Log "=== Run $runId, window $($win.Id) ($($win.Start.ToString('HH:mm'))-$($win.End.ToString('HH:mm')) IST)$(if($DryRun){' [dry run]'})"

  # ---------- window gate: one PR max per window, no catch-up ----------
  $w = @($state.windows | Where-Object { $_.id -eq $win.Id })
  if ($w.Count -gt 0 -and -not $DryRun) {
    if ((-not $Force -or $Chain -gt 0) -and [int]$w[0].errors -ge 3) { Write-Log 'Three errors already this window; waiting for the next one.'; exit 0 }
  }

  $bp = Get-BotPause
  if ($bp -and -not $DryRun) { Write-Log "Bot paused until $(([datetime]::Parse([string]$bp.until)).ToString('ddd HH:mm')): $($bp.why). Delete logs\pause.json to resume."; exit 0 }

  $ghUser = Invoke-Gh api user --jq .login
  # commit identity per clone (no global git config): the account's GitHub noreply address
  $ghId = Invoke-Gh api user --jq .id
  $gitMail = "$ghId+$ghUser@users.noreply.github.com"
  function Set-GitIdentity([string]$p) { & git -C $p config user.name $ghUser 2>$null; & git -C $p config user.email $gitMail 2>$null }
  if (-not $ghUser) { Write-Log 'ERROR: gh is not authenticated.'; if (-not $DryRun) { Set-WindowOutcome $state $win 'error' 'gh auth' }; exit 1 }

  # clean clones from earlier runs (never during a dry/prefetch run: a real run may be using them right now)
  $keepPaths = @(@(Read-Pool 'pending') + @(Read-Pool 'ready') | ForEach-Object { [string]$_.path; [string]$_.localPath } | Where-Object { $_ })
  if (-not $DryRun) { Get-ChildItem $WorkDir -Directory -ErrorAction SilentlyContinue | Where-Object { $keepPaths -notcontains $_.FullName } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }

  # ---------- refresh tracked PRs; learn from merged and closed ones; block repos that rejected us ----------
  # bots (CLA, Codecov, Netlify, stale, review bots) and boilerplate never count as maintainer feedback
  $botRx = '(?i)\[bot\]$|-bot$|^(codecov|netlify|vercel|coderabbitai|sonarcloud|cla-?assistant|claassistant|allcontributors|dependabot|renovate|github-actions|copilot)'
  $noiseRx = '(?i)^\s*(thanks?( you)?( for (the|your) (pr|contribution|pull request))?[.!]*|lgtm[.!]*|\+1)\s*$|CLA|contributor license|codecov|deploy preview'
  $openPrs = @()
  foreach ($p in $state.prs) {
    if ($p.state -in @('MERGED', 'CLOSED')) { continue }
    $info = Invoke-GhJson pr view $p.url --json 'state,mergedAt,comments'
    if ($info) {
      $p.state = $info.state
      if ($info.state -eq 'MERGED') {
        Add-Ledger @{ ev = 'pr_merged'; repo = [string]$p.repo; url = [string]$p.url; cat = [string]$p.cat; kind = [string]$p.kind }
        Write-Log "PR merged: $($p.url)"
        Send-Alert "PR merged: $($p.repo)" "Your PR to $($p.repo)$(if ($p.issue) { " (issue #$($p.issue))" }) was merged." $p.url 'high' 'tada'
      } elseif ($info.state -eq 'CLOSED' -and -not $info.mergedAt) {
        # keep the maintainer's last word: shown on the dashboard and in the ledger
        $last = @($info.comments | Where-Object { [string]$_.author.login -ne $ghUser -and [string]$_.author.login -notmatch $botRx }) | Select-Object -Last 1
        $note = if ($last) { (([string]$last.body) -replace '\s+', ' ').Trim() } else { '' }; if ($note.Length -gt 280) { $note = $note.Substring(0, 277) + '...' }
        $p | Add-Member -Force closeNote $note; $p | Add-Member -Force closedAt ((Get-Ist).ToString('s'))
        Add-Ledger @{ ev = 'pr_closed'; repo = [string]$p.repo; url = [string]$p.url; cat = [string]$p.cat; kind = [string]$p.kind; note = $note }
        $applied = $note -match '(?i)merged (it )?manually|cherry-?pick|applied (it |this |the fix )?(manually|by hand|in|as|via)|landed (in|as|via)|included in|superseded by|merged (in|as|via|with) #?\d|squash(ed)? (it )?in|picked (it )?up in'
        if ($p.selfClosed) { Write-Log "PR $($p.url) was closed by the bot itself; $($p.repo) stays eligible." }
        elseif ($applied) { Add-Ledger @{ ev = 'pr_applied'; repo = [string]$p.repo; url = [string]$p.url; cat = [string]$p.cat }; Write-Log "PR $($p.url) was closed but the maintainer applied the change; $($p.repo) stays eligible. Maintainer: $note"; Send-Alert "Fix applied: $($p.repo)" "Closed, but the maintainer applied the change themselves. Maintainer: $note" $p.url 'default' 'white_check_mark' }
        else {
        if ($state.blockedRepos -notcontains $p.repo) { $state.blockedRepos = @($state.blockedRepos) + $p.repo }
        Write-Log "PR $($p.url) was closed unmerged; not contributing to $($p.repo) again.$(if ($note) { " Maintainer: $note" })"
        Send-Alert "PR closed: $($p.repo)" "Closed without merging; the bot won't contribute to this repo again.$(if ($note) { " Maintainer: $note" })" $p.url 'default' 'x' }
      }
    }
    if ($p.state -eq 'OPEN') { $openPrs += $p }
  }
  Save-State $state
  Write-Log "Open bot PRs: $($openPrs.Count) / $($cfg.maxOpenBotPRs)"

  # ---------- follow-up: answer maintainer feedback on our open PRs first (max maxFollowupsPerPr rounds per PR; bots ignored) ----------
  # every open PR gets a feedback status for the dashboard: waiting / needs-reply / replied / approved / needs-you
  $needs = $null
  foreach ($p in $openPrs) {
    $o, $n = $p.repo.Split('/'); $num = ($p.url -split '/')[-1]
    $v = Invoke-GhJson pr view $p.url --json 'commits,comments,reviews,reviewDecision'
    if (-not $v) { continue }
    $since = [datetime]::Parse(@($v.commits)[-1].committedDate.ToString()).ToUniversalTime()
    if ($p.lastFollowup) { $lf = [datetime]::Parse($p.lastFollowup).ToUniversalTime(); if ($lf -gt $since) { $since = $lf } }
    $fb = @()
    foreach ($c in @($v.comments)) { if ($c.author.login -ne $ghUser -and $c.author.login -notmatch $botRx -and $c.body -notmatch $noiseRx) { $fb += [pscustomobject]@{ at = $c.createdAt; who = $c.author.login } } }
    foreach ($r in @($v.reviews)) { if ($r.author.login -ne $ghUser -and $r.author.login -notmatch $botRx -and (($r.body -and $r.body -notmatch $noiseRx) -or $r.state -eq 'CHANGES_REQUESTED')) { $fb += [pscustomobject]@{ at = $r.submittedAt; who = $r.author.login } } }
    foreach ($c in @(Invoke-GhJson api "repos/$o/$n/pulls/$num/comments")) { if ($c -and $c.user.login -ne $ghUser -and $c.user.login -notmatch $botRx -and $c.user.type -ne 'Bot') { $fb += [pscustomobject]@{ at = $c.created_at; who = $c.user.login } } }
    # kill switch: a maintainer calling it spam / AI slop pauses everything; a CLA/DCO bot means the owner must act
    $spamRx = '(?i)\bspam\b|ai[- ]?slop|\bslop\b|please stop|stop (sending|opening|submitting)|(don''t|do not) (send|open|submit) (more|any|these|such)|low[- ]effort (ai|pr|bot)|bot[- ]spam'
    $hits = @(@($v.comments) + @($v.reviews) | Where-Object { $_ -and [string]$_.author.login -ne $ghUser -and [string]$_.author.login -notmatch $botRx -and [string]$_.body -match $spamRx })
    if ($hits.Count -and -not $p.spamFlag) { $p | Add-Member -Force spamFlag $true; Save-State $state; Set-BotPause "maintainer $($hits[0].author.login) objected on $($p.repo)" $p.url }
    $cla = @(@($v.comments) | Where-Object { $_ -and [string]$_.author.login -match $botRx -and [string]$_.body -match '(?i)contributor license agreement|\bCLA\b|sign(ed)?[- ]off|\bDCO\b' -and [string]$_.body -notmatch '(?i)(all|have) (signed|agreed)|CLA (signed|check passed)|✅' })
    if ($cla.Count -and -not $p.claFlag) { $p | Add-Member -Force claFlag $true; Write-Log "PR $($p.url) asks for a CLA/DCO signature; that needs you."; Send-Alert "Needs you (CLA): $($p.repo)" 'A bot on this PR asks for a CLA or DCO signature. Signing is a legal agreement only you can make: sign it or close the PR.' $p.url 'high' 'pen' }
    $new = @($fb | Where-Object { [datetime]::Parse($_.at.ToString()).ToUniversalTime() -gt $since })
    $lastFb = @($fb | Sort-Object { [datetime]::Parse($_.at.ToString()) }) | Select-Object -Last 1
    $outOfRounds = [int]$p.followups -ge [int]$cfg.maxFollowupsPerPr
    $status = if (($new.Count -and $outOfRounds) -or $p.claFlag -or $p.spamFlag) { 'needs-you' } elseif ($new.Count) { 'needs-reply' } elseif ([string]$v.reviewDecision -eq 'APPROVED') { 'approved' } elseif ($fb.Count) { 'replied' } else { 'waiting' }
    if ($status -eq 'needs-you' -and [string]$p.fb -ne 'needs-you') { Write-Log "PR $($p.url) has new maintainer feedback but the bot already replied $($p.followups) times; it needs you."
      Send-Alert "Needs you: $($p.repo)" "A maintainer wrote again after the bot's $($p.followups) replies. Last from $($lastFb.who)." $p.url 'high' 'raising_hand' }
    $p | Add-Member -Force fb $status; $p | Add-Member -Force fbCount $fb.Count; $p | Add-Member -Force reviewDecision ([string]$v.reviewDecision)
    if ($lastFb) { $p | Add-Member -Force lastFbAt ([string]$lastFb.at); $p | Add-Member -Force lastFbBy ([string]$lastFb.who) }
    if (-not $needs -and $new.Count -and -not $outOfRounds) { $needs = $p }
  }
  Save-State $state
  if ($needs -and -not $DryRun -and -not (Test-ClaudeAvailable)) { Write-Log "Follow-up on $($needs.url) waits: Claude plan limit."; $needs = $null }
  if ($needs -and -not $DryRun) {
    Write-Log "Follow-up needed on $($needs.url)."
    $fuResult = Join-Path $RunDir 'followup.json'
    $fuPrompt = Expand-Template 'FOLLOWUP.md' @{ GH_USER = $ghUser; PR_URL = $needs.url; REPO = $needs.repo; BRANCH = $needs.branch; WORK = $WorkDir; RESULT = $fuResult; BOT = $Bot }
    $fuFile = Join-Path $RunDir 'followup-prompt.md'; [IO.File]::WriteAllText($fuFile, $fuPrompt, $utf8)
    if (-not (Invoke-ClaudeSession $fuFile $RunDir ([double]$cfg.followupBudgetUsd))) { Set-WindowOutcome $state $win 'error' 'follow-up timeout'; exit 1 }
    if (-not (Test-Path $fuResult)) { Write-Log 'ERROR: follow-up wrote no result.'; Set-WindowOutcome $state $win 'error' 'follow-up no result'; exit 1 }
    $fr = Get-Content $fuResult -Raw -Encoding UTF8 | ConvertFrom-Json
    $bf = Join-Path $RunDir 'followup-reply.md'; [IO.File]::WriteAllText($bf, (Format-FollowupReply ([string]$fr.reply)), $utf8)
    if ($fr.status -eq 'withdraw') {
      Invoke-Gh pr comment $needs.url --body-file $bf | Out-Null
      if (Invoke-GhOk pr close $needs.url) { $needs | Add-Member -Force selfClosed $true }
      $state.blockedRepos = @($state.blockedRepos) + $needs.repo
      Write-Log "Withdrew $($needs.url): $($fr.reply)"
      Send-Alert "OSS bot: PR withdrawn ($($needs.repo))" ([string]$fr.reply) $needs.url 'default' 'wastebasket'
    } elseif ($fr.status -eq 'replied' -and $fr.reply) {
      Invoke-Gh pr comment $needs.url --body-file $bf | Out-Null
      Write-Log "Replied on $($needs.url) (pushed: $($fr.pushed))."
      Send-Alert "OSS bot replied on $($needs.repo)" "Maintainer feedback answered$(if ($fr.pushed) { ' and a fix pushed' }). Reply: $($fr.reply)" $needs.url 'default' 'speech_balloon'
    } else { Write-Log "Follow-up: nothing to do ($($fr.reason))." }
    foreach ($p in $state.prs) { if ($p.url -eq $needs.url) {
        if (@('replied', 'withdraw') -contains [string]$fr.status) { $p | Add-Member -Force followups (1 + [int]$p.followups) }
        $p | Add-Member -Force lastFollowup ([DateTime]::UtcNow.ToString('o')) } }
    Set-WindowOutcome $state $win 'followup' $needs.url
    $script:progress = $true; exit 0
  }
  # ---------- PR lifecycle: one automatic CI fix, a single ping after pingAfterDays of silence, close at staleCloseDays ----------
  $ciFixDone = $false
  foreach ($p in @($openPrs | Where-Object { $_.state -eq 'OPEN' })) {
    $v = Invoke-GhJson pr view $p.url --json 'statusCheckRollup,mergeable,baseRefName,createdAt'
    if (-not $v) { continue }
    $ageD = ((Get-Date).ToUniversalTime() - [datetime]::Parse([string]$v.createdAt).ToUniversalTime()).TotalDays
    # deploy previews, coverage and CLA checks often fail for outside contributors regardless of the code: ignored here
    $fails = @($v.statusCheckRollup | Where-Object { $_ -and (@('FAILURE', 'TIMED_OUT', 'STARTUP_FAILURE') -contains [string]$_.conclusion -or @('FAILURE', 'ERROR') -contains [string]$_.state) -and "$($_.name) $($_.context) $($_.workflowName)" -notmatch '(?i)vercel|netlify|cloudflare pages|deploy|preview|codecov|coveralls|sonar|\bcla\b|license/cla|easycla|dco' })
    $p | Add-Member -Force ci $(if ($fails.Count) { 'failing' } elseif (@($v.statusCheckRollup).Count) { 'passing or pending' } else { 'none' })
    if ($fails.Count -and $ageD -ge 0.01 -and -not $p.ciFixTried -and -not $ciFixDone -and -not $DryRun) {
      $ciFixDone = $true; $p | Add-Member -Force ciFixTried $true; Save-State $state
      Invoke-CiFix $p $fails ([string]$v.baseRefName); $script:progress = $true
    }
    if ($DryRun -or [int]$p.fbCount -gt 0) { continue }   # maintainers engaged: the follow-up stage owns it
    # slow repos get longer: close at max(staleCloseDays, 3 x the repo's median merge time)
    $closeAt = [double]$cfg.staleCloseDays
    if ($ageD -ge $closeAt) { $velx = Get-RepoVelocity ([string]$p.repo); if ($velx -and [double]$velx.medianDays -gt 0) { $closeAt = [math]::Max($closeAt, 3 * [double]$velx.medianDays) } }
    $checksRunning = @($v.statusCheckRollup | Where-Object { $_ -and (@('IN_PROGRESS', 'QUEUED', 'PENDING', 'WAITING', 'REQUESTED') -contains [string]$_.status -or [string]$_.state -eq 'PENDING') }).Count -gt 0
    if ($ageD -ge $closeAt) {
      $f = Join-Path $RunDir 'close.md'; [IO.File]::WriteAllText($f, [string]$cfg.staleCloseText, $utf8)
      Invoke-Gh pr comment $p.url --body-file $f | Out-Null
      if (Invoke-GhOk pr close $p.url) { $p | Add-Member -Force selfClosed $true; Write-Log "Closed stale PR $($p.url) after $([int]$ageD) days without a maintainer reply."; Send-Alert "Closed stale PR: $($p.repo)" "No maintainer reply in $([int]$ageD) days; closed to free a slot." $p.url 'low' 'broom' }
    } elseif ($ageD -ge [double]$cfg.pingAfterDays -and -not $p.pinged -and -not $fails.Count -and -not $checksRunning -and [string]$v.mergeable -ne 'CONFLICTING' -and @('Saturday', 'Sunday') -notcontains [string](Get-Ist).DayOfWeek) {
      $f = Join-Path $RunDir 'ping.md'; [IO.File]::WriteAllText($f, [string]$cfg.pingText, $utf8)
      if (Invoke-Gh pr comment $p.url --body-file $f) { $p | Add-Member -Force pinged ((Get-Ist).ToString('s')); Write-Log "Pinged $($p.url) after $([int]$ageD) quiet days." }
    }
  }
  Save-State $state

  $canPublish = $true
  if ($openPrs.Count -ge $cfg.maxOpenBotPRs) { $canPublish = $false; Write-Log 'Open-PR cap reached; fixes will queue until some PRs are merged/closed.' }
  # daily ramp cap (account safety while the merge rate is unproven)
  $prsToday = @($state.prs | Where-Object { ([string]$_.at).StartsWith((Get-Ist).ToString('yyyy-MM-dd')) }).Count
  if ($prsToday -ge [int]$cfg.maxPrsPerDay) { $canPublish = $false; Write-Log "Daily PR cap reached ($prsToday/$($cfg.maxPrsPerDay)); fixes will queue for tomorrow." }
  $prThisWindow = @($state.windows | Where-Object { $_.id -eq $win.Id -and $_.outcome -eq 'pr' }).Count -gt 0
  $pending = @(Read-Pool 'pending'); $ready = @(Read-Pool 'ready')
  $pendTtl = if ($cfg.pendingMaxAgeHours) { [int]$cfg.pendingMaxAgeHours } else { 96 }
  $r0 = $ready.Count; $p0 = $pending.Count
  $ready = @($ready | Where-Object { [datetime]::Parse([string]$_.at) -gt (Get-Ist).AddHours(-[int]$cfg.readyMaxAgeHours) })
  $pending = @($pending | Where-Object { [datetime]::Parse([string]$_.at) -gt (Get-Ist).AddHours(-$pendTtl) -and (Test-Path ([string]$_.path)) })
  if ($r0 -gt $ready.Count -or $p0 -gt $pending.Count) { Write-Log "Expired: $($p0 - $pending.Count) fix(es) never reviewed (>$pendTtl h), $($r0 - $ready.Count) approved fix(es) never published (>$($cfg.readyMaxAgeHours) h)."; Add-Ledger @{ ev = 'expired'; pending = $p0 - $pending.Count; ready = $r0 - $ready.Count } }
  if (-not $DryRun) { Save-Pool 'pending' $pending; Save-Pool 'ready' $ready }
  $aq0 = Get-AgyQuota
  if ($aq0) { Write-Log "Gemini quota (Helium + Hydrogen, shared): $(($aq0.buckets | ForEach-Object { "$($_.window) $([int]($_.remaining * 100))%" }) -join ', ')$(if ($aq0.paused) { " - below reserve, agy coders paused ($($aq0.why))" })." }
  Write-Log "Queues: $($pending.Count) fix(es) waiting for review, $($ready.Count) approved and waiting for a PR slot; Claude reviews in the last hour: $(Get-ReviewsLastHour)/$($cfg.maxReviewsPerHour)."

  # opens one queued, approved fix if this window has no PR yet; re-checks it first (it may have gone stale while queued)
  function Publish-Ready {
    if ($DryRun) { return }
    $q = @(Read-Pool 'ready'); $keep = @(); $done = $false
    foreach ($it in $q) {
      # caps are re-counted per PR: the open-PR and daily limits are the only things that make a fix wait
      $st0 = Read-State; $todayIst = (Get-Ist).ToString('yyyy-MM-dd')
      $openNow = @($st0.prs | Where-Object { $_.state -eq 'OPEN' }).Count; $todayNow = @($st0.prs | Where-Object { ([string]$_.at).StartsWith($todayIst) }).Count
      if ($openNow -ge [int]$cfg.maxOpenBotPRs -or $todayNow -ge [int]$cfg.maxPrsPerDay) { $done = $true }
      if (-not $done -and $cfg.maxPrsPer2h -and (Get-RecentPrCount @($st0.prs)) -ge [int]$cfg.maxPrsPer2h) { Write-Log "2-hour PR cap reached ($($cfg.maxPrsPer2h)); approved fixes wait for the next slot."; $done = $true }
      if ($done) { $keep += $it; continue }
      $pb = Get-PacingBlock ([string]$it.repo) @() @($st0.prs)
      if ($pb) { Write-Log "Approved fix $($it.repo)#$($it.issue) waits: $pb."; $keep += $it; continue }
      $why = @()
      $iv = Invoke-GhJson issue view $it.issue -R $it.repo --json 'state,comments'
      if (-not $iv) { $why += 'issue unreadable' } elseif ($iv.state -ne 'OPEN') { $why += 'issue closed' }
      elseif (@($iv.comments | Where-Object { [datetime]::Parse($_.createdAt.ToString()) -gt [datetime]::Parse([string]$it.at).ToUniversalTime() -and [string]$_.author.login -ne $ghUser -and ((Test-ClaimText ([string]$_.body)) -or $_.body -match '(?i)(fix (branch|is) (is )?ready|github\.com/[\w.-]+/[\w.-]+/(pull|compare|commit)/|修复|提交|対応します)') }).Count -gt 0) { $why += 'claimed after review' }
      if (Test-LinkedPr $it.repo ([int]$it.issue)) { $why += 'a PR is now linked' }
      if ([int]$it.issue -gt 0 -and (Test-DuplicatePr $it.repo ([int]$it.issue))) { $why += 'another open PR mentions the issue' }
      if (-not (Invoke-Gh api "repos/$($it.fork)/branches/$($it.branch)" --jq .name)) { $why += 'branch missing on fork' }
      if ($why.Count) { Write-Log "Queued fix $($it.repo)#$($it.issue) dropped: $($why -join '; ')."; $state.attemptedIssues = @($state.attemptedIssues) + "$($it.repo)#$($it.issue)"; Save-State $state; continue }
      $url = Open-Pr $it ([string]$it.kind) ([string]$it.model)
      if ($url) { $script:prThisWindow = $true; $script:progress = $true } else { $keep += $it }
    }
    Save-Pool 'ready' $keep
  }
  function Open-Pr($res, [string]$kind, [string]$model) {
    $base = [string]$res.baseBranch
    $footer = if ($res.footer) { [string]$res.footer } else { "`n`n---`n<sub>Opened by an automated contributor pipeline run by @${ghUser}: an AI model wrote this fix and a second AI model reviewed it; no human reviewed it before it was opened. Verified locally with ``$($res.testsRun)``. @$ghUser is responsible for it and will follow up on feedback. If it is not wanted, close it and the pipeline will not return to this repository.</sub>" }
    $bodyFile = Join-Path $RunDir "pr-body-$($res.issue).md"; [IO.File]::WriteAllText($bodyFile, ([string]$res.body + $footer), $utf8)
    $forkOwner = ([string]$res.fork).Split('/')[0]
    $conv = if ($res.conventions) { [string]$res.conventions } elseif ($res.localPath -and (Test-Path ([string]$res.localPath))) { Get-RepoConventions ([string]$res.localPath) ([string]$res.repo) $base } else { '' }
    $prTitle = (Format-ConventionalTitle ([string]$res.title) $conv $kind).Replace('"', "'")
    $url = Invoke-Gh pr create -R $res.repo --head "$($forkOwner):$($res.branch)" --base $base --title $prTitle --body-file $bodyFile
    if (-not $url) { Write-Log "ERROR: gh pr create failed for $($res.repo) (the repo may restrict PRs)."; return $null }
    $url = ($url -split "`n")[-1].Trim()
    $st = Read-State
    $st.attemptedIssues = @($st.attemptedIssues) + "$($res.repo)#$($res.issue)"
    $st.prs = @($st.prs) + [pscustomobject]@{ url = $url; repo = $res.repo; issue = [int]$res.issue; branch = $res.branch; window = $win.Id; state = 'OPEN'; at = (Get-Ist).ToString('s'); kind = $kind; model = $model; cat = [string]$res.cat; source = [string]$res.source }
    Add-Ledger @{ ev = 'pr'; run = $runId; kind = $kind; repo = [string]$res.repo; url = $url; cat = [string]$res.cat }
    Set-WindowOutcome $st $win 'pr' $url
    $script:state = Read-State
    Write-Log "PR opened: $url"
    Send-Alert "PR opened: $($res.repo)" "$prTitle" $url 'default' 'rocket'
    return $url
  }
  $script:prThisWindow = $prThisWindow
  Publish-Ready
  # ---------- Stage 2: one Claude session reviews waiting fixes (max reviewBatchSize), at most maxReviewsPerHour sessions ----------
  # Dot-sourced (runs in this scope, so $pending/$ready updates stick). With reviewImmediately (owner, 2026-12-20) it runs as soon as
  # a fix is queued, and at run start for fixes left by an earlier run, instead of waiting for a full batch or the end of the run.
  $reviewedNow = 0
  $reviewStage = {
    if (-not $DryRun -and $pending.Count -gt 0) {
      $reviewsUsed = Get-ReviewsLastHour
      $outOfCands = $produced -eq 0 -or $tried -ge [int]$cfg.localCoderMaxCandidates -or $room -le 0 -or ((Get-Date) - $runStart).TotalMinutes -gt [int]$cfg.localBudgetMinutes
      if (-not (Test-ClaudeAvailable)) { Write-Log "Claude plan limit: $($pending.Count) fix(es) wait for review until it resets." }
      elseif ($reviewsUsed -ge [int]$cfg.maxReviewsPerHour) { Write-Log "Review cap reached ($reviewsUsed/$($cfg.maxReviewsPerHour) this hour); $($pending.Count) fix(es) wait for the next slot." }
      elseif ($cfg.reviewImmediately -or $pending.Count -ge [int]$cfg.reviewBatchSize -or $outOfCands) {
        $batch = @($pending | Select-Object -First ([int]$cfg.reviewBatchSize))
        foreach ($b in $batch) { Invoke-Gh repo fork $b.repo --clone=false | Out-Null }
        Start-Sleep 5
        $badFork = @($batch | Where-Object { -not (Test-ForkOk $_.repo ([string]$_.repoName)) })
        foreach ($b in $badFork) { Write-Log "Fork $ghUser/$($b.repoName) is not a fork of $($b.repo) (name clash?); dropping $($b.repo)#$($b.issue)."; $state.attemptedIssues = @($state.attemptedIssues) + "$($b.repo)#$($b.issue)" }
        if ($badFork.Count) {
          Save-State $state
          $bk = @($badFork | ForEach-Object { "$($_.repo)#$($_.issue)" })
          $batch = @($batch | Where-Object { $bk -notcontains "$($_.repo)#$($_.issue)" })
          Save-Pool 'pending' @(Read-Pool 'pending' | Where-Object { $bk -notcontains "$($_.repo)#$($_.issue)" })
        }
        $items = @(); $convList = @(); $n = 0
        foreach ($b in $batch) {
          $n++; $b | Add-Member -Force result (Join-Path $RunDir "review-$n.json")
          $conv = if ($b.conventions) { [string]$b.conventions } elseif ($b.path -and (Test-Path ([string]$b.path))) { Get-RepoConventions ([string]$b.path) ([string]$b.repo) ([string]$b.base) } else { '(not detected)' }
          $b | Add-Member -Force conventions $conv
          $convList += "### Fix $n`: $($b.repo)#$($b.issue)`n$conv"
          $items += "### Fix $n of $($batch.Count): $($b.repo)#$($b.issue) - $($b.title)`n- REPO: ``$($b.repo)``  ISSUE: $($b.issue)  REPO_NAME: ``$($b.repoName)```n- PATH: ``$($b.path)```n- BRANCH: ``$($b.branch)``  BASE: ``$($b.base)```n- Local coder's report: $($b.summary)`n- RESULT file: ``$($b.result)``"
        }
        $rp = Expand-Template 'REVIEW_BATCH.md' @{ GH_USER = $ghUser; COUNT = $batch.Count; CONVENTIONS = ($convList -join "`n`n"); ITEMS = ($items -join "`n`n") }
        $promptFile = Join-Path $RunDir 'review-prompt.md'; [IO.File]::WriteAllText($promptFile, $rp, $utf8)
        $budget = [double]$cfg.claudeMaxBudgetUsd + [double]$cfg.reviewBudgetPerExtraFixUsd * ($batch.Count - 1)
        Write-Log "Reviewer: Claude reviewing $($batch.Count) fix(es) in one session: $(($batch | ForEach-Object { "$($_.repo)#$($_.issue)" }) -join ', ') (cap `$$budget)"
        Add-Ledger @{ ev = 'review_session'; run = $runId; count = $batch.Count }
        $script:curRepo = (@($batch | ForEach-Object { $_.repo }) -join ', ')
        $okSession = if ($batch.Count) { Invoke-ClaudeSession $promptFile $RunDir $budget } else { $true }
        $script:progress = $true
        if (-not $okSession -and -not (Test-ClaudeAvailable)) { Write-Log 'Review interrupted by the Claude plan limit; fixes stay queued.'; $batch = @() }
        $ready = @(Read-Pool 'ready'); $retry = @()
        foreach ($b in $batch) {
          $script:curCat = [string]$b.cat
          $r = $null; if (Test-Path $b.result) { try { $r = Get-Content $b.result -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
          # a timed-out or crashed session leaves later items unreviewed: keep them queued (one more try), not declined
          if (-not $r -and -not $okSession -and [int]$b.reviewTries -lt 1) { $b | Add-Member -Force reviewTries ([int]$b.reviewTries + 1); $retry += $b; Write-Log "Review: $($b.repo)#$($b.issue) not reached (session failed); kept queued."; continue }
          # the reviewer's result is untrusted: it must match the queued item, and the pushed fix must pass the size gate
          if ($r -and [string]$r.status -eq 'ready') {
            $gate = @()
            if ([string]$r.repo -ne [string]$b.repo -or [int]$r.issue -ne [int]$b.issue) { $gate += "result names $($r.repo)#$($r.issue)" }
            if ([string]$r.fork -ne "$ghUser/$(if ($b.repoName) { [string]$b.repoName } else { ([string]$b.repo).Split('/')[1] })") { $gate += "unexpected fork $($r.fork)" }
            if ($r.baseBranch -and $b.base -and [string]$r.baseBranch -ne [string]$b.base) { $gate += "base $($r.baseBranch) != $($b.base)" }
            if ($r.testsPassed -ne $true) { $gate += 'testsPassed is not true' }
            $gate += @(Get-DiffProblems ([string]$b.path) ([string]$b.base))
            if (-not $gate.Count) {
              $fsha = Invoke-Gh api "repos/$($r.fork)/branches/$($r.branch)" --jq .commit.sha
              $lsha = (& git -C ([string]$b.path) rev-parse HEAD 2>$null | Out-String).Trim()
              if (-not $fsha -or $fsha.Trim() -ne $lsha) { $gate += 'fork branch does not match the reviewed commit' }
            }
            if ($gate.Count) { $r.status = 'gate'; $r | Add-Member -Force reason ("post-review gate: " + ($gate -join '; ')) }
          }
          $st = if ($r) { [string]$r.status } else { 'missing' }
          Add-Ledger @{ ev = 'review'; run = $runId; kind = 'issue'; status = $st; repo = $b.repo; issue = $b.issue; reason = ([string]$r.reason).Substring(0, [Math]::Min(200, ([string]$r.reason).Length)) }
          if ($st -eq 'ready' -and $r.testsPassed -and ([string]$r.branch).StartsWith($cfg.branchPrefix) -and ([string]$r.fork).StartsWith("$ghUser/")) {
            $r | Add-Member -Force at (Get-Ist).ToString('s'); $r | Add-Member -Force kind 'issue'; $r | Add-Member -Force model ([string]$b.model); $r | Add-Member -Force cat ([string]$b.cat); $r | Add-Member -Force source ([string]$b.source); $r | Add-Member -Force conventions ([string]$b.conventions)
            if (-not $r.baseBranch) { $r | Add-Member -Force baseBranch $b.base }
            if (-not $r.localPath) { $r | Add-Member -Force localPath $b.path }
            $ready += $r; $reviewedNow++
            Write-Log "Review: approved $($b.repo)#$($b.issue)."
          } else { Write-Log "Review: declined $($b.repo)#$($b.issue): $(if ($r) { $r.reason } else { 'no result written' })" }
        }
        Save-Pool 'ready' $ready
        $left = @(Read-Pool 'pending' | Where-Object { $k = "$($_.repo)#$($_.issue)"; @($batch | Where-Object { "$($_.repo)#$($_.issue)" -eq $k }).Count -eq 0 }) + $retry
        Save-Pool 'pending' $left; $pending = $left
        Publish-Ready
      }
    }
  }
  if ($cfg.reviewImmediately -and $pending.Count -gt 0) { . $reviewStage }
  $backlog = @(Read-Pool 'pending').Count + @(Read-Pool 'ready').Count
  if (-not $DryRun -and $backlog -ge [int]$cfg.maxBacklog -and (Get-ReviewsLastHour) -ge [int]$cfg.maxReviewsPerHour) {
    Write-Log "Backlog full ($backlog queued fixes) and review cap reached; nothing to do until the next hour."
    exit 0
  }

  # ---------- prefetched queue: skip discovery + triage if a fresh one exists ----------
  $usedQueue = $false; $queueFile = Join-Path $Bot 'queue.json'
  if (-not $DryRun -and (Test-Path $queueFile)) {
    $q = $null; try { $q = Get-Content $queueFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
    Remove-Item $queueFile -ErrorAction SilentlyContinue   # a queue is used at most once
    if ($q -and [datetime]::Parse([string]$q.at) -gt (Get-Date).AddMinutes(-[int]$cfg.queueMaxAgeMinutes)) {
      $openRepos = @($openPrs | ForEach-Object { $_.repo })
      $repoInfo = @{}; $q.repoInfo.PSObject.Properties | ForEach-Object { $repoInfo[$_.Name] = $_.Value }
      $skipRepo = { param($r) $state.blockedRepos -contains $r -or $openRepos -contains $r }
      $cands = @($q.cands | Where-Object { -not (& $skipRepo $_.repository.nameWithOwner) -and $state.attemptedIssues -notcontains "$($_.repository.nameWithOwner)#$($_.number)" })
      $top = @($q.top | Where-Object { -not (& $skipRepo $_.repo) -and $state.attemptedIssues -notcontains "$($_.repo)#$($_.issue)" -and -not (Test-LinkedPr $_.repo $_.issue) })
      if ($top.Count -gt 0) {
        $usedQueue = $true
        $candFile = Join-Path $RunDir 'candidates.json'; [IO.File]::WriteAllText($candFile, (ConvertTo-Json @($top) -Depth 6), $utf8)
        Write-Log "Using prefetched queue from $(([datetime]::Parse([string]$q.at)).ToString('HH:mm')): $(($top | ForEach-Object { "$($_.repo)#$($_.issue)" }) -join ', ')"
      }
    }
  }

  if (-not $usedQueue) {
  # ---------- discovery (GitHub API only, no LLM tokens) ----------
  # 1) reputable repos: >= minStars, not archived/fork, recently updated, with labelled newcomer issues
  $since = (Get-Date).AddDays(-[int]$cfg.maxDaysSincePush).ToString('yyyy-MM-dd')
  $createdBefore = (Get-Date).AddDays(-[int]$cfg.minRepoAgeDays).ToString('yyyy-MM-dd')
  $repoPool = @{}; $globalIssues = @{}
  # 1a) GLOBAL issue-first search (GraphQL: issue + its repo's stars/size/licence in one call; query text is a
  #     variable sent via --input, so PowerShell quoting can't mangle labels or -linked:pr)
  $gq = 'query($q:String!,$c:String){search(type:ISSUE,query:$q,first:100,after:$c){pageInfo{endCursor hasNextPage} nodes{... on Issue{number title url body createdAt authorAssociation assignees(first:1){totalCount} labels(first:15){nodes{name}} comments(last:8){totalCount nodes{body authorAssociation author{login}}} repository{nameWithOwner stargazerCount isFork isArchived diskUsage createdAt pushedAt licenseInfo{key} defaultBranchRef{name} primaryLanguage{name}}}}}}'
  $iFrom = $now.AddDays(-[int]$cfg.maxIssueAgeDays).ToString('yyyy-MM-dd'); $iTo = $now.AddDays(-[int]$cfg.minIssueAgeDays).ToString('yyyy-MM-dd')
  $gqFile = Join-Path $RunDir 'gq.json'; $searchCalls = 0; $rawIssues = 0
  $langRank = @{}; $li = 0; foreach ($l in $cfg.languages) { $langRank[[string]$l] = $li; $li++ }
  $catW = Get-CategoryWeights
  Write-Log "Category weights: $((($catW.GetEnumerator() | Sort-Object Value -Descending) | ForEach-Object { "$($_.Key) $($_.Value)" }) -join ', ')"
  # 1a) category searches: repos by GitHub topic (with their open labelled issues in the same query), best category first
  $rq = 'query($q:String!){search(type:REPOSITORY,query:$q,first:30){nodes{... on Repository{nameWithOwner stargazerCount isFork isArchived diskUsage createdAt pushedAt homepageUrl owner{__typename} licenseInfo{key} defaultBranchRef{name} primaryLanguage{name} issues(first:12,states:OPEN,labels:["bug","good first issue","help wanted","documentation","easy","good-first-issue","beginner friendly"],orderBy:{field:CREATED_AT,direction:DESC}){nodes{number title url body createdAt authorAssociation assignees(first:1){totalCount} labels(first:15){nodes{name}} comments(last:8){totalCount nodes{body authorAssociation author{login}}}}}}}}}'
  $catRepos = 0
  foreach ($cat in @($cfg.categories | Sort-Object { -[double]$catW[$_.id] })) {
    $before = $repoPool.Count
    foreach ($topic in @($cat.topics)) {
      $s = "topic:$topic stars:$($cat.minStars)..$($cat.maxStars) pushed:>$since archived:false fork:false $(if ($cat.createdAfter) { "created:>$($cat.createdAfter)" }) sort:updated-desc"
      [IO.File]::WriteAllText($gqFile, (@{ query = $rq; variables = @{ q = $s } } | ConvertTo-Json -Depth 5 -Compress), $utf8)
      $j = Invoke-GhJson api graphql --input $gqFile; $searchCalls++
      if (-not $j) { Start-Sleep 5; continue }
      foreach ($rp in @($j.data.search.nodes)) {
        if (-not $rp -or $rp.isFork -or $rp.isArchived -or -not $rp.licenseInfo -or [int]$rp.diskUsage -gt [int]$cfg.maxRepoSizeKb) { continue }
        if ($cat.orgOnly -and $rp.owner.__typename -ne 'Organization') { continue }
        if ($cat.needsHomepage -and -not $rp.homepageUrl) { continue }
        if ([datetime]$rp.createdAt -gt [datetime]$createdBefore -or [datetime]$rp.pushedAt -lt [datetime]$since) { continue }
        $rn = $rp.nameWithOwner
        $iss = @($rp.issues.nodes | Where-Object { $_ -and [int]$_.comments.totalCount -le [int]$cfg.maxIssueComments -and [datetime]$_.createdAt -ge [datetime]$iFrom -and [datetime]$_.createdAt -le [datetime]$iTo })
        $rawIssues += @($rp.issues.nodes).Count
        if ($iss.Count -eq 0 -or $repoPool.ContainsKey($rn)) { continue }
        $repoPool[$rn] = [pscustomobject]@{ fullName = $rn; stargazersCount = $rp.stargazerCount; license = [pscustomobject]@{ key = $rp.licenseInfo.key }
          defaultBranch = $rp.defaultBranchRef.name; language = [string]$rp.primaryLanguage.name; size = $rp.diskUsage; cat = $cat.id }
        $globalIssues[$rn] = @($iss | ForEach-Object { [pscustomobject]@{ number = $_.number; title = $_.title; url = $_.url; createdAt = $_.createdAt; body = $_.body
              authorAssociation = [string]$_.authorAssociation; comments = @($_.comments.nodes); commentsTotal = [int]$_.comments.totalCount; labels = @($_.labels.nodes); assignees = $(if ([int]$_.assignees.totalCount -gt 0) { @('assigned') } else { @() }) } })
      }
      Start-Sleep -Milliseconds 500
    }
    $catRepos += $repoPool.Count - $before
    Write-Log "Category '$($cat.name)' (weight $($catW[$cat.id])): $($repoPool.Count - $before) repos with open labelled issues."
  }
  # 1b) issue searches (category 'general'): issues where a maintainer invited a PR, and open issues in repos that merged
  #     our PRs, come first; then the language x label search
  $issueSource = @{}; $prioRepos = @{}; $iq = @()
  foreach ($ph in @($cfg.inviteSearchPhrases)) { $iq += [pscustomobject]@{ q = "is:issue is:open no:assignee -linked:pr archived:false `"$ph`" in:comments created:$iFrom..$iTo sort:updated-desc"; src = 'invited'; pages = 1 } }
  foreach ($fr in @(@($state.prs) | Where-Object { $_.state -eq 'MERGED' } | ForEach-Object { [string]$_.repo } | Sort-Object -Unique | Where-Object { $state.blockedRepos -notcontains $_ })) {
    $iq += [pscustomobject]@{ q = "is:issue is:open no:assignee -linked:pr repo:$fr created:$iFrom..$iTo sort:created-desc"; src = 'friendly'; pages = 1 } }
  foreach ($lang in $cfg.languages) {
    $labels = if (@($cfg.priorityLanguages) -contains $lang) { @($cfg.searchLabels) } else { @($cfg.searchLabels | Select-Object -First 2) }
    foreach ($lbl in $labels) {
      $sort = if ($lbl -eq 'bug') { 'sort:reactions-desc' } else { 'sort:interactions-desc' }
      $iq += [pscustomobject]@{ q = "is:issue is:open no:assignee -linked:pr archived:false language:$lang label:`"$lbl`" comments:<=$($cfg.maxIssueComments) created:$iFrom..$iTo $sort"; src = 'label'; pages = [int]$cfg.searchPages } } }
  foreach ($qq in $iq) {
      $s = $qq.q
      $cur = $null
      for ($pg = 0; $pg -lt $qq.pages; $pg++) {
        [IO.File]::WriteAllText($gqFile, (@{ query = $gq; variables = @{ q = $s; c = $cur } } | ConvertTo-Json -Depth 5 -Compress), $utf8)
        $j = Invoke-GhJson api graphql --input $gqFile; $searchCalls++
        if (-not $j) { Start-Sleep 5; break }
        foreach ($n in @($j.data.search.nodes)) {
          $rp = $n.repository; if (-not $n -or -not $rp) { continue }
          $rawIssues++
          if ($rp.stargazerCount -lt [int]$cfg.minStars -or $rp.isFork -or $rp.isArchived -or -not $rp.licenseInfo -or [int]$rp.diskUsage -gt [int]$cfg.maxRepoSizeKb) { continue }
          if ([datetime]$rp.createdAt -gt [datetime]$createdBefore -or [datetime]$rp.pushedAt -lt [datetime]$since) { continue }
          $rn = $rp.nameWithOwner
          if (-not $repoPool.ContainsKey($rn)) {
            $repoPool[$rn] = [pscustomobject]@{ fullName = $rn; stargazersCount = $rp.stargazerCount; license = [pscustomobject]@{ key = $rp.licenseInfo.key }
              defaultBranch = $rp.defaultBranchRef.name; language = [string]$rp.primaryLanguage.name; size = $rp.diskUsage; cat = 'general' }
            $globalIssues[$rn] = @()
          }
          if (-not $issueSource.ContainsKey([string]$n.url)) { $issueSource[[string]$n.url] = $qq.src }
          if ($qq.src -ne 'label') { $prioRepos[$rn] = $true }
          if (@($globalIssues[$rn] | Where-Object { $_.number -eq $n.number }).Count -eq 0) {
            $globalIssues[$rn] += [pscustomobject]@{ number = $n.number; title = $n.title; url = $n.url; createdAt = $n.createdAt; body = $n.body
              authorAssociation = [string]$n.authorAssociation; comments = @($n.comments.nodes); commentsTotal = [int]$n.comments.totalCount; labels = @($n.labels.nodes); assignees = $(if ([int]$n.assignees.totalCount -gt 0) { @('assigned') } else { @() }) }
          }
        }
        if (-not $j.data.search.pageInfo.hasNextPage) { break }
        $cur = $j.data.search.pageInfo.endCursor; Start-Sleep -Milliseconds 700
      }
  }
  Write-Log "Issue sources: $(@($issueSource.Values | Where-Object { $_ -eq 'invited' }).Count) maintainer-invited, $(@($issueSource.Values | Where-Object { $_ -eq 'friendly' }).Count) from repos that merged our PRs."
  Write-Log "Global issue search: $searchCalls queries, $rawIssues issues, $($repoPool.Count) repos pass stars/size/licence/activity."
  # 1b) fallback: the old repo-first search, only if the global search came back thin
  if ($repoPool.Count -lt [int]$cfg.minGlobalRepos) {
    foreach ($lang in $cfg.languages) {
      foreach ($flag in '--good-first-issues', '--help-wanted-issues') {
        $res = Invoke-GhJson search repos --language $lang --stars ">=$($cfg.minStars)" $flag '>=2' --archived=false --updated ">=$since" --created "<=$createdBefore" `
          --sort updated --limit 100 --json 'fullName,stargazersCount,license,isFork,defaultBranch,language,size'
        foreach ($r in @($res)) { if ($r -and -not $r.isFork -and $r.license -and [int]$r.size -le [int]$cfg.maxRepoSizeKb -and -not $repoPool.ContainsKey($r.fullName)) { $r | Add-Member -Force cat 'general'; $repoPool[$r.fullName] = $r } }
      }
    }
    Write-Log "Repo-first fallback search: $($repoPool.Count) repos in pool."
  }
  $openRepos = @($openPrs | ForEach-Object { $_.repo })
  # global-search repos first (preferred languages first, random within a language), then fallback repos
  $queuedRepos = @(@(Read-Pool 'pending') + @(Read-Pool 'ready') | ForEach-Object { [string]$_.repo })
  $prsNow = @($state.prs)
  $repoList = @($repoPool.Keys | Where-Object { $state.blockedRepos -notcontains $_ -and -not (Get-PacingBlock $_ $queuedRepos $prsNow) } |
      Sort-Object @{ Expression = { if ($prioRepos.ContainsKey($_)) { 0 } else { 1 } } }, @{ Expression = { if ($globalIssues.ContainsKey($_)) { 0 } else { 1 } } }, @{ Expression = { -[double]$catW[[string]$repoPool[$_].cat] } }, @{ Expression = { $l = ([string]$repoPool[$_].language).ToLower().Replace('c#', 'csharp'); if ($langRank.ContainsKey($l)) { $langRank[$l] } else { 99 } } }, @{ Expression = { Get-Random } })
  $catCount = ($repoPool.Values | Group-Object cat | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', '
  Write-Log "Repo pool by category: $catCount"
  Write-Log "Repo pool: $($repoPool.Count) repos ($($globalIssues.Count) with search-matched issues), $($repoList.Count) eligible."

  $policyVersion = 4   # bump when the policy check changes: cached OK verdicts from older checks are re-vetted
  $repoInfo = @{}; $why = @{}; $pre = @(); $checked = 0
  function Add-Why($k) { if ($why.ContainsKey($k)) { $why[$k]++ } else { $why[$k] = 1 } }
  $minCreated = $now.AddDays(-[int]$cfg.maxIssueAgeDays); $maxCreated = $now.AddDays(-[int]$cfg.minIssueAgeDays)

  # policy results (CONTRIBUTING / AI policy) are cached per repo for repoCacheHours: saves ~4 min per run
  $cacheFile = Join-Path $Bot 'repo-cache.json'; $cache = @{}
  if (Test-Path $cacheFile) { try { (Get-Content $cacheFile -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cache[$_.Name] = $_.Value } } catch {} }
  $cacheCut = (Get-Date).AddHours(-[int]$cfg.repoCacheHours); $fetched = 0
  foreach ($r in $repoList) {
    if ($fetched -ge 60 -or $checked -ge 300 -or $pre.Count -ge [int]$cfg.candidatesToTriage) { break }
    $checked++
    # owner-kept skip list, e.g. practice repos whose 'issues' are newcomer exercises in languages this PC cannot test
    if (@($cfg.skipRepos) -contains $r) { Add-Why 'skip list'; continue }
    $ce = $cache[$r]
    $ttlCut = if ($ce -and -not $ce.ok) { (Get-Date).AddHours(-[int]$cfg.repoRejectCacheHours) } else { $cacheCut }   # rejections are kept longer
    if ($ce -and [datetime]::Parse([string]$ce.at) -gt $ttlCut -and [string]$ce.why -ne 'no CONTRIBUTING' -and ((-not $ce.ok -and ([string]$ce.why -ne 'AI restricted' -or [int]$ce.pv -ge $policyVersion)) -or ($ce.ok -and $ce.PSObject.Properties.Name -contains 'needsAssign' -and [int]$ce.pv -ge $policyVersion))) {
      if (-not $ce.ok) { Add-Why ([string]$ce.why); continue }
      $snips = @($ce.snips); $issueFirst = [bool]$ce.issueFirst; $noTypo = [bool]$ce.noTypo; $needsAssign = [bool]$ce.needsAssign
    } else {
      $fetched++
      # 2) contribution policy: CONTRIBUTING optional (README is checked instead); any AI-restricting language excludes the repo
      $cp = Invoke-GhJson api "repos/$r/community/profile"
      $texts = @(); $docs = @()
      if ($cp -and $cp.files.contributing) {
        $t = Invoke-Gh api $cp.files.contributing.url -H 'Accept: application/vnd.github.raw'
        if ($t) { $texts += $t; $docs += [pscustomobject]@{ path = 'CONTRIBUTING.md'; text = $t } }
      } else { Add-Why 'no CONTRIBUTING (allowed)' }
      foreach ($pth in 'AI_POLICY.md', '.github/AI_POLICY.md', 'AI.md', 'docs/AI_POLICY.md', 'AGENTS.md', 'CLAUDE.md', '.github/copilot-instructions.md', 'CODE_OF_CONDUCT.md', 'README.md', '.github/PULL_REQUEST_TEMPLATE.md') {
        $t = Invoke-Gh api "repos/$r/contents/$pth" -H 'Accept: application/vnd.github.raw'
        if ($t) { $texts += $t; $docs += [pscustomobject]@{ path = $pth; text = $t } }
      }
      $pol = Get-AiPolicy $docs; $snips = @($pol.snips); $banned = $pol.banned
      # CLA / DCO: signing is a legal statement by the owner; skip unless the owner has signed for that org (claSignedOwners)
      if (($texts -join "`n") -match '(?i)contributor license agreement|\bCLA\b|cla-assistant|easycla|developer certificate of origin|\bDCO\b|signed-off-by|sign[- ]off (on |all )?(your|each|every) commit|git commit -s\b' -and @($cfg.claSignedOwners) -notcontains $r.Split('/')[0]) {
        Add-Why 'CLA/DCO required'; $cache[$r] = @{ at = (Get-Date).ToString('o'); ok = $false; why = 'CLA/DCO required'; pv = $policyVersion }; continue }
      if ($banned) { Add-Why 'AI restricted'; Write-Log "Skip $r : contribution docs restrict AI: $($pol.why)"; $cache[$r] = @{ at = (Get-Date).ToString('o'); ok = $false; why = 'AI restricted'; pv = $policyVersion; snips = @($pol.why) }; continue }
      $issueFirst = ($texts -join "`n") -match '(?i)((open|create|file|raise) an issue (first|before)|discuss\w*.{0,60}before (opening|submitting|sending|making) (a |any )?(pull request|PR)|(pull requests?|PRs?) (without|must (have|reference|link)|need|require\w*).{0,40}issue)'
      # repos that say they don't want typo-only / cosmetic PRs are excluded from typo mode
      $noTypo = ($texts -join "`n") -match '(?i)((typo|spelling|cosmetic|whitespace)[^.\n]{0,80}(not (be )?accept|will be closed|discourag|do not|don''t|avoid|reject)|(do not|don''t|please don''t|avoid)[^.\n]{0,40}(typo|spelling|cosmetic))'
      # repos that want contributors assigned before a PR: no drive-by PRs of any kind
      $needsAssign = ($texts -join "`n") -match '(?i)(assigned (to you )?before (you )?(start|open|submit|work)|wait (to be|until you are|until) assigned|wait for (a maintainer|someone|us|the maintainers?|a team member) to assign|must be assigned|only (work on|submit|open).{0,30}assigned|(only|we only) (accept|review|merge|consider)[^.\n]{0,40}assigned|(get|be) assigned (to )?(the |an )?issue (before|first)|ask (a maintainer )?to be assigned)'
      if ($needsAssign) { $issueFirst = $true }
      $snips = @($snips | Select-Object -First 8)
      $m0 = $repoPool[$r]
      $cache[$r] = @{ at = (Get-Date).ToString('o'); ok = $true; pv = $policyVersion; snips = $snips; issueFirst = [bool]$issueFirst; noTypo = [bool]$noTypo; needsAssign = [bool]$needsAssign
        stars = $m0.stargazersCount; license = $m0.license.key; defaultBranch = $m0.defaultBranch; language = [string]$m0.language }
    }
    $m = $repoPool[$r]
    $repoInfo[$r] = [pscustomobject]@{ stars = $m.stargazersCount; license = $m.license.key; defaultBranch = $m.defaultBranch; language = [string]$m.language; aiPolicySnippets = $snips; issueFirst = [bool]$issueFirst; noTypo = [bool]$noTypo }
    if ($needsAssign) { Add-Why 'repo requires assignment'; continue }
    $vel = Get-RepoVelocity $r
    if ($vel -and -not $vel.ok) { Add-Why ([string]$vel.why); continue }
    $repoInfo[$r] | Add-Member -Force velocity $(if ($vel) { [double]$vel.score } else { 0.4 })

    # 3) unassigned, recent-enough, quiet issues: from the global search if we have them, else per-label listing
    $found = 0
    if ($globalIssues.ContainsKey($r)) { $issSets = @(, @($globalIssues[$r])) }
    else { $issSets = @(foreach ($label in $cfg.issueLabels) { , @(Invoke-GhJson issue list -R $r --state open --label $label --limit 30 --json 'number,title,url,createdAt,comments,labels,body,assignees') }) }
    foreach ($iss in $issSets) {
      foreach ($i in @($iss)) {
        if (-not $i -or @($i.assignees).Count -gt 0) { continue }
        $key = "$r#$($i.number)"
        $c = [datetime]::Parse($i.createdAt.ToString())
        $isrc = if ($issueSource.ContainsKey([string]$i.url)) { $issueSource[[string]$i.url] } else { 'label' }
        $maxC = [int]$cfg.maxIssueComments + $(if ($isrc -ne 'label') { 4 } else { 0 })
        if ([Math]::Max(@($i.comments).Count, [int]$i.commentsTotal) -gt $maxC -or $c -lt $minCreated -or $c -gt $maxCreated) { continue }
        if ($state.attemptedIssues -contains $key -or @(@($state.plannerRejected) | Where-Object { ([string]$_).StartsWith("$key@") -and ($_ -split '@')[-1] -ge (Get-Ist).AddDays(-10).ToString('yyyy-MM-dd') }).Count -or @($pre | Where-Object { $_.url -eq $i.url }).Count -gt 0) { continue }
        if ($found -ge [int]$(if ($cfg.candidatesPerRepo) { $cfg.candidatesPerRepo } else { 2 })) { continue }
        # language-independent: a fix branch / commit / compare link, a fix/... branch name, or a posted patch / before-after code
        $fixRx = '(?is)(github\.com/[\w.-]+/[\w.-]+/(compare|commit|tree)/|`(fix|bugfix|hotfix|patch)/[\w./-]+`|```\s*(diff|patch)\b|^\s*[-+]{3} [ab]/|#[^\n]{0,24}\bbefore\b.{0,400}#[^\n]{0,24}\bafter\b)'
        $human = @($i.comments | Where-Object { [string]$_.author.login -notmatch '(?i)\[bot\]$|^(coderabbitai|github-actions|dependabot|codecov|sonarcloud|netlify|vercel|stale|copilot)' })
        if (@($human | Where-Object { Test-ClaimText ([string]$_.body) }).Count -gt 0) { Add-Why 'issue claimed in comments'; continue }
        if (@($human | Where-Object { $_.body -match $fixRx }).Count -gt 0) { Add-Why 'fix already posted in comments'; continue }
        $ilbl = (@($i.labels | ForEach-Object { $_.name }) -join ' | ')
        if ($ilbl -match '(?i)feedback|needs[- ]?(design|discussion|decision|info|triage|repro|confirmation)|question|blocked|wontfix|won''t fix|on[- ]hold|waiting|duplicate|invalid|stale|in progress|claimed|assigned') { Add-Why 'issue label needs decision'; continue }
        if (Test-LinkedPr $r $i.number) { Add-Why 'issue has linked PR'; continue }
        $maint = @($human | Where-Object { @('OWNER', 'MEMBER', 'COLLABORATOR') -contains [string]$_.authorAssociation })
        $pre += [pscustomobject]@{ repository = [pscustomobject]@{ nameWithOwner = $r }; cat = [string]$repoPool[$r].cat; number = $i.number; title = $i.title; url = $i.url
          source = $isrc; authorAssociation = [string]$i.authorAssociation; invited = (@($maint | Where-Object { Test-InviteText ([string]$_.body) }).Count -gt 0); maintainerCommented = ($maint.Count -gt 0)
          createdAt = $i.createdAt; commentsCount = @($i.comments).Count; labels = $i.labels; body = $i.body
          recentComments = (@($human | Select-Object -Last 4 | ForEach-Object { $cb = [string]$_.body; if ($cb.Length -gt 600) { $cb = $cb.Substring(0, 600) }; "[$($_.author.login)] $cb" }) -join "`n---`n") }
        $found++
      }
    }
    if ($found -eq 0) { Add-Why 'no suitable issues' }
  }
  [IO.File]::WriteAllText($cacheFile, ($cache | ConvertTo-Json -Depth 6), $utf8)
  # widen the proactive/typo pool with repos vetted OK in earlier runs (policy cached, metadata stored)
  $poolCut = (Get-Date).AddHours(-[int]$cfg.repoRejectCacheHours)
  foreach ($k in @($cache.Keys)) {
    $ce = $cache[$k]
    if ($repoInfo.ContainsKey($k) -or -not $ce.ok -or -not $ce.defaultBranch -or $state.blockedRepos -contains $k -or $openRepos -contains $k) { continue }
    if ([datetime]::Parse([string]$ce.at) -lt $poolCut -or [int]$ce.pv -lt $policyVersion) { continue }
    $repoInfo[$k] = [pscustomobject]@{ stars = $ce.stars; license = $ce.license; defaultBranch = $ce.defaultBranch; language = [string]$ce.language; aiPolicySnippets = @($ce.snips); issueFirst = [bool]$ce.issueFirst; noTypo = [bool]$ce.noTypo }
  }
  Write-Log "Vetted $checked repos ($fetched fetched, $($checked - $fetched) from cache); $($pre.Count) candidate issues. Rejected: $(($why.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', ')"

  $cands = @($pre | Select-Object -First ([int]$cfg.candidatesToTriage))

  if ($cands.Count -eq 0 -and -not $cfg.proactive) {
    Write-Log 'No candidates this window.'
    if (-not $DryRun) { Set-WindowOutcome $state $win 'none' 'no candidates after vetting' }
    exit 0
  }

  # ---------- local triage with Ollama (no Anthropic tokens) ----------
  $ollamaUp = $false
  try { Invoke-RestMethod "$($cfg.ollamaUrl)/api/tags" -TimeoutSec 5 | Out-Null; $ollamaUp = $true } catch {
    try { Start-Process ollama -ArgumentList 'serve' -WindowStyle Hidden; Start-Sleep 8; Invoke-RestMethod "$($cfg.ollamaUrl)/api/tags" -TimeoutSec 5 | Out-Null; $ollamaUp = $true } catch {}
  }
  $scored = @()
  $repoFail = Get-RepoFailPenalty (Join-Path $Bot 'ledger.jsonl')
  foreach ($c in $cands) {
    # the issue search's language: qualifier matches ANY language in a repo; require the repo's PRIMARY language to be one we can build and test
    # (2026-12-20: CSS-primary fork-commit-merge Crystal/Vyper exercises and a Swift macOS app reached the coders and burned a whole run)
    if (-not (Test-LanguageSupported ([string]$repoInfo[$c.repository.nameWithOwner].language))) { continue }
    # heuristic baseline (used alone if Ollama is down): favour bugs/docs, short focused issues; avoid features
    $lbl = (@($c.labels | ForEach-Object { $_.name }) -join ' ').ToLower()
    # rank by EASINESS (what a small model can finish and verify), not by how interesting the bug is
    $score = 5 - [int]$c.commentsCount * 0.5; $tri = $null
    # "good first issue" is often reserved for human newcomers (and is claimed fast): small boost only
    if ($lbl -match 'easy|trivial|low[- ]hanging|starter') { $score += 3 } elseif ($lbl -match 'good first|beginner') { $score += 1 }
    if ($lbl -match 'doc|typo|test|lint|chore') { $score += 3 } elseif ($lbl -match 'bug') { $score += 2 }
    # a concrete error trace/repro makes a bug locatable and verifiable
    if ([string]$c.body -match '(?i)Traceback \(most recent call last\)|\b\w+(Error|Exception): |panic: |stack trace|at [\w.$<>]+\([\w.]+:\d+\)|steps to reproduce|minimal (repro|example)') { $score += 3 }
    if ($lbl -match 'enhancement|feature|proposal|design|discussion|rfc|refactor|performance|epic|breaking') { $score -= 3 }
    if ($c.title -match '(?i)refactor|redesign|architecture|migrat|rewrite|support for|integrat|overhaul|performance|memory leak|race|deadlock|flaky') { $score -= 3 }
    $bl = ([string]$c.body).Length
    if ($bl -gt 4000) { $score -= 3 } elseif ($bl -gt 2000) { $score -= 1 } elseif ($bl -gt 0 -and $bl -lt 800) { $score += 1 }
    if ($ollamaUp) {
      $bodyText = [string]$c.body; if ($bodyText.Length -gt 3000) { $bodyText = $bodyText.Substring(0, 3000) }
      $q = @{
        model = $cfg.ollamaModel; stream = $false; think = $false; format = 'json'
        options = @{ num_ctx = 8192; temperature = 0 }
        messages = @(@{ role = 'user'; content = "Rate this GitHub issue for a newcomer making a small pull request. size: small = one file and under ~30 changed lines, medium = 2-3 files, large = anything bigger or needing design. alreadyHandled = true if any comment (in any language) claims the issue, says someone is working on it, links or describes a ready fix/branch/PR, or posts the fix itself. kind = what the issue asks for (a question or support request is question). reproducible = the issue gives concrete steps, input, an error message or expected-vs-actual output that pins down the faulty behaviour. blockedExternally = the fix waits on another project's release or change, or on a choice only the maintainers can make. testableOffline = a unit test or script inside this repository could show the bug and the fix without a GUI app, browser, device, specific OS or desktop, account or network service. Reply as JSON: {`"clarity`":1-5,`"size`":`"small|medium|large`",`"filesTouched`":number,`"needsMaintainerDecision`":true|false,`"alreadyHandled`":true|false,`"kind`":`"bug|docs|feature|question|chore`",`"reproducible`":true|false,`"blockedExternally`":true|false,`"testableOffline`":true|false,`"summary`":`"one sentence`"}`n`nRepository: $($c.repository.nameWithOwner)`nTitle: $($c.title)`n`n$bodyText`n`nRecent comments (author in brackets):`n$(if ($c.recentComments) { $c.recentComments } else { '(none)' })" })
      } | ConvertTo-Json -Depth 5
      try {
        $script:curRepo = $c.repository.nameWithOwner
        $gt = Invoke-Gemini (($q | ConvertFrom-Json).messages[0].content) -Json
        if ($gt) { $tri = $gt | ConvertFrom-Json } else {
          $tg = Get-Date
          $r = Invoke-RestMethod "$($cfg.ollamaUrl)/api/chat" -Method Post -Body ([Text.Encoding]::UTF8.GetBytes($q)) -ContentType 'application/json' -TimeoutSec 300
          Add-ModelLog $cfg.ollamaModel 'triage' (($q | ConvertFrom-Json).messages[0].content) $r.message.content ((Get-Date) - $tg).TotalSeconds
          $tri = $r.message.content | ConvertFrom-Json }
        if ($tri.alreadyHandled -eq $true) {
          # remembered for 10 days (the planner-rejected list), so later runs skip it at vetting instead of re-triaging it
          Write-Log "Triage: $($c.repository.nameWithOwner)#$($c.number) already handled in comments; dropped."
          $pk = "$($c.repository.nameWithOwner)#$($c.number)"; $pcut = (Get-Ist).AddDays(-10).ToString('yyyy-MM-dd')
          $state | Add-Member -Force plannerRejected (@(@($state.plannerRejected) | Where-Object { $_ -and ($_ -split '@')[-1] -ge $pcut -and -not ([string]$_).StartsWith("$pk@") }) + "$pk@$((Get-Ist).ToString('yyyy-MM-dd'))"); Save-State $state
          continue }
        $score += [int]$tri.clarity * 2 + $(switch ($tri.size) { 'small' { 6 } 'medium' { 0 } default { -8 } }) - $(if ($tri.needsMaintainerDecision) { 6 } else { 0 })
      } catch { }
    }
    $rn = $c.repository.nameWithOwner
    $wants = [bool]$c.invited -or @('OWNER', 'MEMBER', 'COLLABORATOR') -contains [string]$c.authorAssociation
    $risk = Get-IssueRisk ([string]$c.title) ([string]$c.body) ([string]$c.recentComments) $tri $wants
    if ($risk.drop) { Write-Log "Triage: $rn#$($c.number) dropped: $($risk.drop)."; continue }
    $score += $risk.delta - [double]$repoFail[$rn]
    $riskWhy = @($risk.why, $(if ($repoFail[$rn]) { "repo had recent declines (-$($repoFail[$rn]))" })) | Where-Object { $_ }
    $cw = [double]$catW[[string]$c.cat]; $score += [math]::Round($cw * [double]$cfg.categoryScoreScale, 1)
    $vel = if ($repoInfo[$rn].PSObject.Properties.Name -contains 'velocity') { [double]$repoInfo[$rn].velocity } else { 0.4 }
    $score += [math]::Round($vel * [double]$cfg.velocityScoreScale, 1)
    if ($c.invited) { $score += [double]$cfg.invitedBonus } elseif ($c.maintainerCommented) { $score += 4 }
    if ($c.source -eq 'friendly') { $score += [double]$cfg.friendlyBonus }
    # an issue the maintainers filed themselves is one they want fixed
    if (@('OWNER', 'MEMBER', 'COLLABORATOR') -contains [string]$c.authorAssociation) { $score += [double]$(if ($null -ne $cfg.maintainerIssueBonus) { $cfg.maintainerIssueBonus } else { 6 }) }
    # "good first issue" alone in a big repo: kept for human newcomers and crowded
    if ($lbl -match 'good first|beginner' -and $lbl -notmatch 'bug|help wanted|doc' -and [int]$repoInfo[$rn].stars -gt 10000) { $score -= 4 }
    # layout bugs with no selector/property to anchor them are guesswork without a browser
    if ("$($c.title) $($c.body)" -match '(?i)\b(overlap\w*|overflow\w*|padding|margin|z-index|misalign\w*|layout|status ?bar|safe[- ]area|viewport|cut off|hidden (behind|under))\b' -and [string]$c.body -notmatch '\.[a-z][\w-]+\s*\{|class(Name)?=|[a-z-]+:\s*-?\d+(px|rem|em|%|vh|vw)') { $score -= 6 }
    $scored += [pscustomobject]@{
      cat = [string]$c.cat; catWeight = $cw; velocity = $vel; source = [string]$c.source; invited = [bool]$c.invited
      repo = $rn; issue = $c.number; title = $c.title; url = $c.url; comments = $c.commentsCount
      labels = @($c.labels | ForEach-Object { $_.name }); score = $score; localTriage = $tri; risk = ($riskWhy -join ', ')
      stars = $repoInfo[$rn].stars; license = $repoInfo[$rn].license; defaultBranch = $repoInfo[$rn].defaultBranch; language = $repoInfo[$rn].language
      aiPolicySnippets = $repoInfo[$rn].aiPolicySnippets
    }
  }
  $perRepo = @{}; $top = @()
  foreach ($s in ($scored | Sort-Object score -Descending)) {
    if ($perRepo[$s.repo] -ge 2) { continue }
    $perRepo[$s.repo] = 1 + [int]$perRepo[$s.repo]; $top += $s
    if ($top.Count -ge [int]$cfg.candidatesForClaude) { break }
  }
  $candFile = Join-Path $RunDir 'candidates.json'
  [IO.File]::WriteAllText($candFile, (ConvertTo-Json @($top) -Depth 6), $utf8)
  Write-Log "Local triage: $(if($ollamaUp){'Ollama ' + $cfg.ollamaModel}else{'Ollama unavailable, heuristic'}). Top: $(($top | ForEach-Object { "$($_.repo)#$($_.issue)[$($_.score)]" }) -join ', ')"

  }   # end of fresh discovery

  if ($Prefetch) {
    $qobj = [pscustomobject]@{ at = (Get-Date).ToString('o'); cands = @($cands); top = @($top); repoInfo = $repoInfo }
    [IO.File]::WriteAllText($queueFile, ($qobj | ConvertTo-Json -Depth 10), $utf8)
    Write-Log "Prefetch saved: $($top.Count) ranked candidates, $($repoInfo.Count) vetted repos."
    exit 0
  }
  if ($DryRun) { Write-Log "Dry run finished. Candidates: $candFile"; exit 0 }

  $resultFile = Join-Path $RunDir 'result.json'

  # ---------- Stage 1: local model codes the fix (free); Claude only reviews ----------
  $localOk = $null; $tried = 0; $produced = 0
  $pending = @(Read-Pool 'pending'); $queuedKeys = @(($pending + @(Read-Pool 'ready')) | ForEach-Object { "$($_.repo)#$($_.issue)" })
  $room = [int]$cfg.maxBacklog - @(Read-Pool 'pending').Count - @(Read-Pool 'ready').Count
  if ($room -le 0) { Write-Log "Backlog full ($($cfg.maxBacklog) queued fixes); not coding new ones this run." }
  foreach ($cand in $top) {
    if ($room -le 0 -or $pending.Count -ge [int]$cfg.reviewBatchSize) { break }
    if ($queuedKeys -contains "$($cand.repo)#$($cand.issue)") { continue }
    if ($tried -ge [int]$cfg.localCoderMaxCandidates) { break }
    $pb = Get-PacingBlock $cand.repo @(@($pending) + @(Read-Pool 'ready') | ForEach-Object { [string]$_.repo })
    if ($pb) { Write-Log "Skip $($cand.repo)#$($cand.issue) for now: $pb."; continue }
    $sz = if ($cand.localTriage) { [string]$cand.localTriage.size } else { '' }
    $coderOrder = Get-CoderOrder $sz
    if ($coderOrder.Count -eq 0) { $aqx = Get-AgyQuota; Write-Log "No coder available$(if ($aqx -and $aqx.paused) { ": Gemini quota low ($($aqx.why)) until $(([datetime]::Parse([string]$aqx.until)).ToLocalTime().ToString('ddd HH:mm'))" }) and local coders are off; not coding this run."; break }
    if (((Get-Date) - $runStart).TotalMinutes -gt [int]$cfg.localBudgetMinutes) { Write-Log 'Local coding time budget used up.'; break }
    $tried++; $script:progress = $true
    $src = @($cands | Where-Object { $_.repository.nameWithOwner -eq $cand.repo -and $_.number -eq $cand.issue })[0]
    $repoName = $cand.repo.Split('/')[1]
    $path = Join-Path $WorkDir "$repoName-$($cand.issue)"
    $branch = "$($cfg.branchPrefix)issue-$($cand.issue)"
    Write-Log "Local coder: preparing $($cand.repo)#$($cand.issue) ($($cand.title))"
    # deterministic prep: fork, clone upstream, add fork remote, branch
    $ErrorActionPreference = 'Continue'
    & git clone --quiet --depth 30 --single-branch --no-tags "https://github.com/$($cand.repo).git" $path 2>$null
    if ($LASTEXITCODE -ne 0) { $ErrorActionPreference = 'Stop'; Write-Log 'Clone failed; next candidate.'; continue }
    & git -C $path remote add fork "https://github.com/$ghUser/$repoName.git" 2>$null
    & git -C $path checkout --quiet -b $branch 2>$null
    Set-GitIdentity $path
    $ErrorActionPreference = 'Stop'
    $body = [string]$src.body; if ($body.Length -gt 6000) { $body = $body.Substring(0, 6000) + "`n[...truncated]" }
    $altBranch = Get-ContributingTargetBranch $path $cand.defaultBranch
    if ($altBranch) {
      Write-Log "Skip $($cand.repo)#$($cand.issue): CONTRIBUTING targets non-default branch '$altBranch' (default is '$($cand.defaultBranch)')."
      $state.attemptedIssues = @($state.attemptedIssues) + "$($cand.repo)#$($cand.issue)"; Save-State $state
      Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue; continue
    }
    $conventions = Get-RepoConventions $path $cand.repo $cand.defaultBranch
    Write-Log "Conventions ($($cand.repo)): $(($conventions -split "`n")[0..1] -join '; ')"
    $script:curRepo = $cand.repo; $script:curLang = $cand.language; $script:curSource = 'issue'; $script:curCat = [string]$cand.cat
    # free planning pass: where to change what; also a cheap feasibility gate before spending coder time
    $plan = Get-FixPlan $cand $body $path
    $planText = ''
    if ($plan) {
      Add-Ledger @{ ev = 'plan'; run = $runId; repo = $cand.repo; issue = $cand.issue; lang = $cand.language; feasible = [bool]$plan.feasible; est = $plan.estChangedLines; source = [string]$cand.source; velocity = $cand.velocity }
      if ($plan.feasible -eq $false) {
        Write-Log "Planner: not feasible for a small PR ($($plan.reason)); next candidate (retried after 10 days)."
        $pk = "$($cand.repo)#$($cand.issue)"; $pcut = (Get-Ist).AddDays(-10).ToString('yyyy-MM-dd')
        $pr0 = @(@($state.plannerRejected) | Where-Object { $_ -and ($_ -split '@')[-1] -ge $pcut -and -not ([string]$_).StartsWith("$pk@") })
        $state | Add-Member -Force plannerRejected (@($pr0) + "$pk@$((Get-Ist).ToString('yyyy-MM-dd'))"); Save-State $state
        $tried--; Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue; continue
      }
      $planText = "PLANNER NOTES (an automated first look; verify against the code, it can be wrong):`n- Likely files: $((@($plan.targetFiles) | Select-Object -First 6) -join ', ')`n- Root cause: $($plan.rootCause)`n- Plan: $($plan.editPlan)`n- Suggested test command: $($plan.testCmd)"
      Write-Log "Planner: $((@($plan.targetFiles) | Select-Object -First 3) -join ', ') (~$($plan.estChangedLines) lines)."
    }
    $setupNote = Invoke-ProjectSetup $cand.language $path (Join-Path $RunDir "setup-$($cand.issue).log")
    # deterministic code windows around the names in the issue (+ the planner's files), so the local model can edit in its first few turns
    $loc = ''; try { $loc = [string](Get-LocatedContext $path @($plan.targetFiles) "$($cand.title)`n$body") } catch { Write-Log "Located context failed: $($_.Exception.Message)" }
    if ($loc) { $planText = ($planText + "`n`n" + $loc).Trim(); Write-Log "Located code context: $($loc.Length) chars." }
    $lr = Join-Path $RunDir "local-result-$($cand.issue).json"
    $lp = Expand-Template 'LOCAL_CODER.md' @{ SETUP = (Get-SetupText $cand.language) + $setupNote; PLAN = $planText; CONVENTIONS = $conventions; PATH = $path; BRANCH = $branch; ISSUE = $cand.issue; REPO = $cand.repo; TITLE = $cand.title; BODY = $body; RESULT = $lr }
    $lpf = Join-Path $RunDir "local-prompt-$($cand.issue).md"; [IO.File]::WriteAllText($lpf, $lp, $utf8)
    $ok = $false; $usedModel = $null
    Write-Log "Coder order (size=$(if($sz){$sz}else{'?'})): $($coderOrder -join ' -> ')"
    foreach ($m in $coderOrder) {
      if (((Get-Date) - $runStart).TotalMinutes -gt [int]$cfg.localBudgetMinutes) { break }
      Write-Log "Local coder: $m working on $($cand.repo)#$($cand.issue)..."
      $o = Invoke-CoderAttempt $m $lpf $path $lr $cand.defaultBranch "$($cand.issue)" $true
      $ok = $o.ok; $rep = $o.rep
      if ($ok) { $usedModel = $m; break }
      # Gemini read the issue and code and chose to stop (BOT_RESULT ok=false, nothing committed): the issue needs a design
      # decision, is blocked upstream or is unclear. A weaker coder after it only guesses (2026-12-20: mimo spent 8 min each
      # on stretchly#1788, eslint-config-love#2346 and apexcharts-card#1342 after Helium had refused them for sound reasons).
      $refused = $m -like 'agy:*' -and $o.commits -eq 0 -and $o.rep -and $o.rep.ok -eq $false
      & git -C $path reset --quiet --hard "origin/$($cand.defaultBranch)" 2>$null; & git -C $path clean -fdq -e .venv -e node_modules 2>$null; Remove-Item $lr -ErrorAction SilentlyContinue
      if ($refused) {
        $rs = ([string]$o.rep.summary -replace '\s+', ' ').Trim(); if ($rs.Length -gt 200) { $rs = $rs.Substring(0, 200) + '...' }
        Write-Log "Coder: $m judged $($cand.repo)#$($cand.issue) unfit$(if ($rs) { " ($rs)" }); not handing it to another coder."
        Add-Ledger @{ ev = 'coder_refused'; run = $runId; repo = $cand.repo; issue = $cand.issue; model = $m; cat = [string]$cand.cat; reason = $rs }
        break
      }
    }
    $state.attemptedIssues = @($state.attemptedIssues) + "$($cand.repo)#$($cand.issue)"; Save-State $state
    if ($ok) {
      $gate = Test-FixGate $path $cand.defaultBranch $sz $src
      if (-not $gate) { $gate = Get-ProofGate $rep $src $path $cand.defaultBranch }
      if ($gate) { Write-Log "Pre-review check rejected $($cand.repo)#$($cand.issue): $gate."; Add-Ledger @{ ev = 'gate'; run = $runId; repo = $cand.repo; issue = $cand.issue; cat = [string]$cand.cat; model = $usedModel; why = $gate }; $ok = $false }
    }
    if ($ok) {
      $chg = @(@($rep.changes) | Where-Object { $_ } | ForEach-Object { "``$($_.file)``: `"$($_.issueQuote)`" ($($_.why))" }) -join '; '
      $pending += [pscustomobject]@{ repo = $cand.repo; issue = [int]$cand.issue; title = $cand.title; path = $path; branch = $branch; repoName = $repoName
        base = $cand.defaultBranch; language = $cand.language; cat = [string]$cand.cat; model = $usedModel; source = [string]$cand.source; at = (Get-Ist).ToString('s'); conventions = $conventions
        summary = "($usedModel) $($rep.summary) Tests: $($rep.testsRun). Regression test fails before the fix: $(if ($null -eq $rep.failsBeforeFix) { 'not reported' } else { $rep.failsBeforeFix }). Changes mapped to the issue: $(if ($chg) { $chg } else { 'none given' })" }
      Save-Pool 'pending' $pending; $produced++; $room--
      Write-Log "Queued for review: $($cand.repo)#$($cand.issue) ($($pending.Count) waiting)."
      if ($cfg.reviewImmediately) { . $reviewStage }
    }
  }

  # ---------- Stage 2: review waiting fixes (see $reviewStage above) ----------
  . $reviewStage
  $issueWork = $produced -gt 0 -or $pending.Count -gt 0 -or @(Read-Pool 'ready').Count -gt 0

  # ---------- Stage 1b: proactive mode - provable defects found by a linter, no issue needed ----------
  if (-not $localOk -and -not $issueWork -and $cfg.proactive -and (Get-ReviewsLastHour) -lt [int]$cfg.maxReviewsPerHour -and (Test-ClaudeAvailable)) {
    $pLangs = @($cfg.proactiveLanguages)
    $friendly = @(@($state.prs) | Where-Object { $_.state -eq 'MERGED' } | ForEach-Object { [string]$_.repo } | Select-Object -Unique)
    $pool = @($repoInfo.Keys | Where-Object { (-not $cfg.proactiveFriendlyOnly -or $friendly -contains $_) -and $pLangs -contains $repoInfo[$_].language -and -not $repoInfo[$_].issueFirst -and $state.attemptedIssues -notcontains "$_#proactive" } | Get-Random -Count 1000 | Select-Object -First ([int]$cfg.proactiveRepos))
    Write-Log "Proactive: scanning $($pool.Count) vetted repos ($($pLangs -join '/'); error-class checks only)."
    foreach ($r in $pool) {
      if (((Get-Date) - $runStart).TotalMinutes -gt [int]$cfg.localBudgetMinutes) { Write-Log 'Local coding time budget used up.'; break }
      $repoName = $r.Split('/')[1]; $path = Join-Path $WorkDir "$repoName-proactive"; $plang = [string]$repoInfo[$r].language
      $ErrorActionPreference = 'Continue'
      & git clone --quiet --depth 1 "https://github.com/$r.git" $path 2>$null
      if ($LASTEXITCODE -ne 0) { $ErrorActionPreference = 'Stop'; continue }
      $ErrorActionPreference = 'Stop'
      $state.attemptedIssues = @($state.attemptedIssues) + "$r#proactive"; Save-State $state
      $lint = Get-LintFindings $plang $path (Join-Path $RunDir "lint-$repoName")
      $finds = if ($lint) { @($lint.finds) } else { @() }
      $tool = if ($lint) { $lint.tool } else { 'n/a' }
      if ($finds.Count -lt 1 -or $finds.Count -gt [int]$cfg.proactiveMaxFindings) {
        Write-Log "Proactive: $r ($tool) -> $($finds.Count) findings (want 1-$($cfg.proactiveMaxFindings)); skip."
        Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue; continue
      }
      $list = ($finds | ForEach-Object { "- $($_.file):$($_.line) [$($_.code)] $($_.msg)" }) -join "`n"
      Write-Log "Proactive: $r ($tool) -> $($finds.Count) findings: $((($finds | ForEach-Object { $_.code }) | Sort-Object -Unique) -join ', ')"
      $script:curRepo = $r; $script:curLang = $plang; $script:curSource = "lint:$tool"
      $ErrorActionPreference = 'Continue'
      & git -C $path fetch --quiet --depth 200 origin 2>$null
      $branch = "$($cfg.branchPrefix)fix-$((($finds | ForEach-Object { $_.code }) | Sort-Object -Unique | Select-Object -First 2) -join '-')".ToLower()
      & git -C $path remote add fork "https://github.com/$ghUser/$repoName.git" 2>$null
      & git -C $path checkout --quiet -b $branch 2>$null
      Set-GitIdentity $path
      $ErrorActionPreference = 'Stop'
      $lr = Join-Path $RunDir 'local-result-proactive.json'
      $body = "A static analyser ($tool) reported these possible defects on the default branch. For each one, decide whether it is a REAL bug (it would fail or misbehave at runtime). Fix only the real ones, minimally; leave false positives (e.g. names defined dynamically, intentional patterns, environment/config problems) untouched and mention them in your summary. If none are real, set ok=false.`n`n$list"
      $proConv = Get-RepoConventions $path $r $repoInfo[$r].defaultBranch
      $lp = Expand-Template 'LOCAL_CODER.md' @{ SETUP = (Get-SetupText $plang); PLAN = ''; CONVENTIONS = $proConv; PATH = $path; BRANCH = $branch; ISSUE = '0'; REPO = $r; TITLE = 'Fix defects reported by static analysis'; BODY = $body; RESULT = $lr }
      $lp = $lp.Replace('ISSUE #0 in', 'TASK in').Replace(' (#0)', '')
      $lpf = Join-Path $RunDir 'local-prompt-proactive.md'; [IO.File]::WriteAllText($lpf, $lp, $utf8)
      $defBranch = $repoInfo[$r].defaultBranch
      foreach ($m in @($cfg.coders) | Where-Object { $_ }) {
        if (((Get-Date) - $runStart).TotalMinutes -gt [int]$cfg.localBudgetMinutes) { break }
        Write-Log "Proactive: $m fixing $r..."
        $o = Invoke-CoderAttempt $m $lpf $path $lr $defBranch 'proactive' $false
        $ok = $o.ok; $rep = $o.rep
        if ($ok) {
          $localOk = [pscustomobject]@{ mode = 'proactive'; tool = $tool; findings = $list; path = $path; branch = $branch; repoName = $repoName; report = $rep; model = $m
            cand = [pscustomobject]@{ repo = $r; issue = 0; defaultBranch = $defBranch } }
          break
        }
        & git -C $path reset --quiet --hard "origin/$defBranch" 2>$null; & git -C $path clean -fdq -e .venv -e node_modules 2>$null; Remove-Item $lr -ErrorAction SilentlyContinue
      }
      if ($localOk) { break }
    }
  }

  # ---------- Stage 1c: typo fixes in docs (codespell finds them, Gemini/Ollama vets each one; no coder, no Claude) ----------
  if (-not $localOk -and -not $issueWork -and $cfg.typoMode) {
    if (-not ($state.PSObject.Properties.Name -contains 'typoRepos')) { $state | Add-Member typoRepos @() }
    $cut = (Get-Date).AddDays(-[int]$cfg.typoRepoCooldownDays)
    $recent = @($state.typoRepos | Where-Object { $_ -and [datetime]::Parse([string]$_.at) -gt $cut } | ForEach-Object { $_.repo })
    $todayIst = (Get-Ist).ToString('yyyy-MM-dd')
    $typoToday = @($state.prs | Where-Object { $_.kind -eq 'typo' -and ([string]$_.at).StartsWith($todayIst) }).Count
    if ($typoToday -ge [int]$cfg.maxTypoPrsPerDay) { Write-Log "Typo mode: daily cap reached ($typoToday/$($cfg.maxTypoPrsPerDay)); skipped." }
    $pool = if ($typoToday -ge [int]$cfg.maxTypoPrsPerDay) { @() } else { @($repoInfo.Keys | Where-Object { -not $repoInfo[$_].issueFirst -and -not $repoInfo[$_].noTypo -and $recent -notcontains $_ } | Get-Random -Count 1000 | Select-Object -First ([int]$cfg.typoRepos)) }
    if ($pool.Count) { Write-Log "Typo scan: $($pool.Count) vetted repos with codespell." }
    # English prose docs only: no changelogs, licences, translations, vendored or test fixtures
    $typoSkip = '(?i)((^|/)(changelog|changes|history|news|release[-_ ]?notes|authors|contributors|license|copying|notice|third[-_ ]?party|vendor|node_modules|locales?|i18n|l10n|translations?|tests?|fixtures|testdata)([./_-]|$)|[._-](zh|cn|tw|ja|jp|ko|kr|ru|es|fr|de|pt|br|it|tr|vi|fa|ar|he|pl|uk|id|th|hi)([-_.][a-z]+)?\.(md|rst)$)'
    $ignore = 'nd,te,ue,ot,fo,ba,ser,som,ans,ist,ro,iff,crate,mis,afile,hist,datas,ure,thru,master,files,ser,wit,aas,ned,inout,fpr,pres'
    foreach ($r in $pool) {
      $state.typoRepos = @($state.typoRepos) + [pscustomobject]@{ repo = $r; at = (Get-Date).ToString('o') }; Save-State $state
      $repoName = $r.Split('/')[1]; $path = Join-Path $WorkDir "$repoName-typo"
      Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue
      $ErrorActionPreference = 'Continue'
      & git clone --quiet --depth 1 "https://github.com/$r.git" $path 2>$null
      if ($LASTEXITCODE -ne 0) { $ErrorActionPreference = 'Stop'; continue }
      $docs = @(& git -C $path ls-files -- '*.md' '*.rst' 2>$null | Where-Object { $_ -and $_ -notmatch $typoSkip } | Select-Object -First 400)
      $hits = @()
      Push-Location $path
      for ($i = 0; $i -lt $docs.Count; $i += 80) {
        $chunk = $docs[$i..([Math]::Min($i + 79, $docs.Count - 1))]
        $hits += @(& python -m codespell_lib --builtin clear --quiet-level 3 --ignore-words-list $ignore @chunk 2>$null | Where-Object { $_ -match ' ==> ' -and $_ -notmatch '==> .*,' })
      }
      Pop-Location
      $ErrorActionPreference = 'Stop'
      # drop hits inside code: fenced/indented blocks, inline `code`, URLs, link targets, HTML tags
      $maskRx = '(`[^`]*`|https?://\S+|\]\([^)]*\)|<[^>]+>|\{\{[^}]*\}\})'
      $byFile = @{}; $hits2 = @()
      foreach ($h in $hits) {
        if ($h -notmatch '^(?<f>.+?):(?<n>\d+): (?<w>.+?) ==> (?<r>.+)$') { continue }
        $f = $Matches.f; $n = [int]$Matches.n; $w = $Matches.w.Trim(); $rt = $Matches.r.Trim()
        if (-not $byFile.ContainsKey($f)) {
          $lines = @([IO.File]::ReadAllText((Join-Path $path $f)) -split "`n"); $code = New-Object bool[] ($lines.Count + 1); $inF = $false; $isRst = $f -like '*.rst'
          for ($k = 0; $k -lt $lines.Count; $k++) {
            $ln = $lines[$k].TrimEnd("`r")
            if ($ln -match '^\s*(```|~~~)') { $inF = -not $inF; $code[$k + 1] = $true; continue }
            $code[$k + 1] = $inF -or ($ln -match '^(\t| {4,})(?![-*+] |\d+\. )') -or ($isRst -and $ln -match '^\s{3,}\S')
          }
          $byFile[$f] = [pscustomobject]@{ lines = $lines; code = $code }
        }
        $fi = $byFile[$f]; if ($n -lt 1 -or $n -gt $fi.lines.Count -or $fi.code[$n]) { continue }
        $masked = [regex]::Replace($fi.lines[$n - 1], $maskRx, ' ')
        if ($masked -notmatch ('(?<![\w-])' + [regex]::Escape($w) + '(?![\w-])')) { continue }
        if (@($hits2 | Where-Object { $_.f -eq $f -and $_.n -eq $n -and $_.w -eq $w }).Count) { continue }
        $hits2 += [pscustomobject]@{ f = $f; n = $n; w = $w; r = $rt; text = "${f}:${n}: $w ==> $rt" }
      }
      $hits = @($hits2 | ForEach-Object { $_.text })
      if ($hits.Count -lt [int]$cfg.typoMinFixes -or $hits.Count -gt [int]$cfg.typoMaxFixes) {
        Write-Log "Typo: $r -> $($hits.Count) prose typos (want $($cfg.typoMinFixes)-$($cfg.typoMaxFixes)); skip."
        Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue; continue
      }
      # second opinion: a model rejects identifiers, names, URLs, foreign/intentional words
      $judge = "A spell checker proposes these fixes in the English documentation of the GitHub project $r (format file:line: wrong ==> right).`nFor each, decide if it is a genuine misspelling in prose. Reject any that would change a code identifier, API/function/variable name, CLI flag, file name, URL, proper noun, product name, quoted program output, non-English text, or an intentional spelling.`nReply as JSON: {`"reject`":[`"wrong word`", ...]} (empty list if all are genuine).`n`n" + ($hits -join "`n")
      $verdict = Invoke-SmallLlm $judge 8192
      if (-not $verdict) { Write-Log "Typo: $r -> no model available to vet the fixes; skip."; Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue; continue }
      $rej = @(); try { $rej = @(($verdict | ConvertFrom-Json).reject | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim().ToLower() }) } catch { Write-Log "Typo: $r -> unreadable verdict; skip."; continue }
      $keepObj = @($hits2 | Where-Object { $rej -notcontains $_.w.ToLower() })
      $keep = @($keepObj | ForEach-Object { $_.text })
      if ($keep.Count -lt [int]$cfg.typoMinFixes) { Write-Log "Typo: $r -> only $($keep.Count) left after the reviewer model rejected $($rej.Count); skip."; Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue; continue }
      # apply exactly the vetted fixes ourselves, on their lines only and outside code spans (no blanket codespell -w)
      $files = @($keepObj | ForEach-Object { $_.f } | Sort-Object -Unique)
      foreach ($f in $files) {
        $full = Join-Path $path $f; $bytes = [IO.File]::ReadAllBytes($full)
        $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        $lines = @([IO.File]::ReadAllText($full) -split "`n")
        foreach ($h in @($keepObj | Where-Object { $_.f -eq $f })) {
          $parts = [regex]::Split($lines[$h.n - 1], $maskRx)
          for ($k = 0; $k -lt $parts.Count; $k += 2) { $parts[$k] = [regex]::Replace($parts[$k], '(?<![\w-])' + [regex]::Escape($h.w) + '(?![\w-])', $h.r.Replace('$', '$$')) }
          $lines[$h.n - 1] = -join $parts
        }
        [IO.File]::WriteAllText($full, ($lines -join "`n"), (New-Object System.Text.UTF8Encoding $bom))
      }
      $ErrorActionPreference = 'Continue'
      $branch = "$($cfg.branchPrefix)fix-typos"
      & git -C $path checkout --quiet -b $branch 2>$null
      Set-GitIdentity $path
      & git -C $path remote add fork "https://github.com/$ghUser/$repoName.git" 2>$null
      & git -C $path add -A -- $files 2>$null
      & git -C $path commit --quiet -m 'docs: fix typos' -m 'Spelling mistakes found with codespell; each change was checked before committing.' 2>$null
      $changed = @(& git -C $path diff --name-only HEAD~1 HEAD 2>$null | Where-Object { $_ })
      $ErrorActionPreference = 'Stop'
      if ($LASTEXITCODE -ne 0 -or $changed.Count -eq 0) { Write-Log "Typo: $r -> nothing committed; skip."; Remove-Item -Recurse -Force $path -ErrorAction SilentlyContinue; continue }
      $table = ($keep | ForEach-Object { $f, $rest = $_ -split ':', 3; $pair = ($_ -split ': ', 2)[1]; "| ``$f`` | $($pair.Replace(' ==> ', ' → ')) |" }) -join "`n"
      Write-Log "Typo: $r -> $($keep.Count) fixes in $($changed.Count) file(s) (rejected $($rej.Count))."
      $localOk = [pscustomobject]@{ mode = 'typo'; path = $path; branch = $branch; repoName = $repoName; table = $table; count = $keep.Count; model = 'codespell'
        cand = [pscustomobject]@{ repo = $r; issue = 0; defaultBranch = $repoInfo[$r].defaultBranch } }
      break
    }
  }

  # fork only now that there is a tested fix: failed attempts no longer leave forks on the account
  if ($localOk) { Invoke-Gh repo fork $localOk.cand.repo --clone=false | Out-Null; Start-Sleep 5 }

  if ($localOk -and $localOk.mode -eq 'typo') {
    # deterministic: push the commit to the fork and write the result ourselves (no Claude tokens)
    $c = $localOk.cand; $pushed = $false
    for ($k = 0; $k -lt 3 -and -not $pushed; $k++) {
      $ErrorActionPreference = 'Continue'
      & git -C $localOk.path push --quiet fork $localOk.branch 2>$null; $pushed = ($LASTEXITCODE -eq 0)
      $ErrorActionPreference = 'Stop'
      if (-not $pushed) { Start-Sleep 15 }
    }
    if (-not $pushed) { Write-Log "Typo: push to fork failed for $($c.repo)."; Set-WindowOutcome $state $win 'error' 'typo push failed'; exit 1 }
    $tbody = "Fixes $($localOk.count) spelling mistake$(if($localOk.count -ne 1){'s'}) in the documentation. Documentation only; no code is changed.`n`n| File | Fix |`n|---|---|`n$($localOk.table)"
    $resObj = [pscustomobject]@{ status = 'ready'; repo = $c.repo; issue = 0; branch = $localOk.branch; fork = "$ghUser/$($localOk.repoName)"; baseBranch = $c.defaultBranch
      title = 'docs: fix typos'; body = $tbody; testsRun = 'codespell (documentation-only change)'; testsPassed = $true; localPath = $localOk.path
      footer = "`n`n---`n<sub>Opened by an automated contributor pipeline run by @${ghUser}: typos found with codespell, each one checked by an AI model; no human reviewed this before it was opened. If it is not wanted, close it and the pipeline will not return to this repository.</sub>" }
    [IO.File]::WriteAllText($resultFile, ($resObj | ConvertTo-Json -Depth 4), $utf8)
  } elseif ($localOk -and $localOk.mode -eq 'proactive') {
    $c = $localOk.cand
    $rp = Expand-Template 'REVIEW_PROACTIVE.md' @{ GH_USER = $ghUser; TOOL = $localOk.tool; REPO = $c.repo; REPO_NAME = $localOk.repoName; BRANCH = $localOk.branch; PATH = $localOk.path
      BASE = $c.defaultBranch; RESULT = $resultFile; FINDINGS = $localOk.findings; LOCAL_SUMMARY = "($($localOk.model)) $($localOk.report.summary) Tests: $($localOk.report.testsRun)" }
    $promptFile = Join-Path $RunDir 'review-prompt.md'; [IO.File]::WriteAllText($promptFile, $rp, $utf8)
    Write-Log "Reviewer: Claude reviewing proactive fix in $($c.repo)"
    Add-Ledger @{ ev = 'review_session'; run = $runId; count = 1; kind = 'proactive' }; $script:progress = $true
    if (-not (Invoke-ClaudeSession $promptFile $RunDir)) { Set-WindowOutcome $state $win 'error' 'review timeout'; exit 1 }
  } elseif ($issueWork -or $DryRun) {
    if ($DryRun) { Write-Log 'Dry run finished.' } else { Write-Log "Run done: $produced new fix(es) queued, $reviewedNow approved this run." }
    exit 0
  } elseif ($cfg.claudeFallback -and $top.Count -gt 0 -and (Get-ReviewsLastHour) -lt [int]$cfg.maxReviewsPerHour -and (Test-ClaudeAvailable)) {
    Add-Ledger @{ ev = 'review_session'; run = $runId; count = 0; fallback = $true }; $script:progress = $true
    Write-Log 'Local coder found no fix; Claude fallback enabled.'
    $prompt = Expand-Template 'PROMPT.md' @{ GH_USER = $ghUser; GIT_MAIL = $gitMail; CANDIDATES = $candFile; WORK = $WorkDir; RESULT = $resultFile; BOT = $Bot
      BRANCH_PREFIX = $cfg.branchPrefix; MAX_DIFF = $cfg.maxDiffLines; MAX_FILES = $cfg.maxChangedFiles }
    $promptFile = Join-Path $RunDir 'prompt.md'; [IO.File]::WriteAllText($promptFile, $prompt, $utf8)
    Write-Log "Claude fallback: model=$($cfg.claudeFallbackModel) cap=`$$($cfg.claudeFallbackBudgetUsd)"
    if (-not (Invoke-ClaudeSession $promptFile $RunDir ([double]$cfg.claudeFallbackBudgetUsd) ([string]$cfg.claudeFallbackModel))) { Set-WindowOutcome $state $win 'error' 'timeout'; exit 1 }
  } else {
    Write-Log "No fix this run: no tested fix from the local coder ($tried issue candidate(s) + proactive scan)."
    if (-not $script:prThisWindow) { Set-WindowOutcome $state $win 'none' 'local coder found no tested fix' }; exit 0
  }

  if (-not (Test-Path $resultFile)) { Write-Log 'ERROR: Claude wrote no result file.'; Set-WindowOutcome $state $win 'error' 'no result'; exit 1 }
  $res = Get-Content $resultFile -Raw -Encoding UTF8 | ConvertFrom-Json
  $prKind = if ($localOk) { if ($localOk.mode) { [string]$localOk.mode } else { 'issue' } } else { 'fallback' }
  Add-Ledger @{ ev = 'review'; run = $runId; kind = $prKind; status = [string]$res.status; repo = [string]$res.repo; issue = $res.issue; reason = ([string]$res.reason).Substring(0, [Math]::Min(200, ([string]$res.reason).Length)) }

  if ($res.status -ne 'ready') {
    Write-Log "Declined: $($res.reason)"
    foreach ($sk in @($res.skipped)) { if ($sk.repo) { $state.attemptedIssues = @($state.attemptedIssues) + "$($sk.repo)#$($sk.issue)" } }
    if ($localOk -and $localOk.cand.issue) { $state.attemptedIssues = @($state.attemptedIssues) + "$($localOk.cand.repo)#$($localOk.cand.issue)" }
    if (-not $script:prThisWindow) { Set-WindowOutcome $state $win 'none' ([string]$res.reason) }
    exit 0
  }

  # ---------- deterministic validation before any outward action ----------
  $key = "$($res.repo)#$($res.issue)"
  $state.attemptedIssues = @($state.attemptedIssues) + $key; Save-State $state
  $problems = @()
  $proactive = [int]$res.issue -eq 0
  if ($proactive) {
    if (-not $repoInfo.ContainsKey([string]$res.repo) -or $repoInfo[[string]$res.repo].issueFirst) { $problems += 'repo not vetted for proactive PRs' }
  } elseif (@($top | Where-Object { $_.repo -eq $res.repo -and $_.issue -eq [int]$res.issue }).Count -eq 0) { $problems += 'issue not in vetted candidate list' }
  if ($res.testsPassed -ne $true) { $problems += 'tests not passing' }
  if (-not ([string]$res.branch).StartsWith($cfg.branchPrefix)) { $problems += 'bad branch name' }
  if (-not ([string]$res.fork).StartsWith("$ghUser/")) { $problems += 'fork not owned by bot user' }
  elseif (-not (Test-ForkOk ([string]$res.repo) (([string]$res.fork).Split('/')[1]))) { $problems += 'fork is not a fork of this repo' }
  $base = [string]$res.baseBranch; if (-not $base -and $repoInfo.ContainsKey([string]$res.repo)) { $base = $repoInfo[[string]$res.repo].defaultBranch }
  $problems += @(Get-DiffProblems ([string]$res.localPath) $base)
  $br = Invoke-Gh api "repos/$($res.fork)/branches/$($res.branch)" --jq .name
  if (-not $br) { $problems += 'branch not on fork' }
  if (-not $proactive -and (Test-LinkedPr $res.repo ([int]$res.issue))) { $problems += 'a PR is already linked to this issue' }
  if (-not $proactive -and (Test-DuplicatePr $res.repo ([int]$res.issue))) { $problems += 'another open PR mentions this issue' }
  $state = Read-State
  # caps and pacing as they are now (this run may already have opened PRs)
  $pbNow = Get-PacingBlock ([string]$res.repo) @() @($state.prs)
  if ($pbNow) { $problems += "pacing: $pbNow" }
  $openNow2 = @($state.prs | Where-Object { $_.state -eq 'OPEN' }).Count; $todayNow2 = @($state.prs | Where-Object { ([string]$_.at).StartsWith((Get-Ist).ToString('yyyy-MM-dd')) }).Count
  if ($openNow2 -ge [int]$cfg.maxOpenBotPRs -or $todayNow2 -ge [int]$cfg.maxPrsPerDay) { $canPublish = $false }
  if ($cfg.maxPrsPer2h -and (Get-RecentPrCount @($state.prs)) -ge [int]$cfg.maxPrsPer2h) { $canPublish = $false }

  if ($problems.Count -gt 0) {
    Write-Log "Validation failed, PR not opened: $($problems -join '; ')"
    if (-not $script:prThisWindow) { Set-WindowOutcome $state $win 'none' ("validation: " + ($problems -join '; ')) }; exit 0
  }
  if (-not $canPublish) {
    $res | Add-Member -Force at (Get-Ist).ToString('s'); $res | Add-Member -Force kind $prKind; $res | Add-Member -Force model $(if ($localOk) { [string]$localOk.model } else { 'claude-fallback' })
    if (-not $res.baseBranch) { $res | Add-Member -Force baseBranch $base }
    Save-Pool 'ready' (@(Read-Pool 'ready') + $res); Write-Log "Approved $($res.repo); queued for the next free PR slot."; exit 0
  }

  # ---------- open the PR ----------
  if (-not $res.baseBranch) { $res | Add-Member -Force baseBranch $base }
  $url = Open-Pr $res $prKind $(if ($localOk) { [string]$localOk.model } else { 'claude-fallback' })
  if (-not $url) { Set-WindowOutcome (Read-State) $win 'error' 'pr create failed'; exit 1 }
  exit 0
}
catch {
  Write-Log "ERROR: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"
  try { if (-not $DryRun) { Set-WindowOutcome (Read-State) $win 'error' $_.Exception.Message } } catch {}
  exit 1
}
finally {
  $mutex.ReleaseMutex()
  # continuous mode: a run that made progress hands over to the next one immediately; a run with nothing to do waits for the hourly trigger
  if ($script:progress -and -not $DryRun -and $cfg.continuous) {
    Write-Log 'Starting the next run now (continuous mode).'
    Start-Process powershell.exe -WindowStyle Hidden -WorkingDirectory $Bot -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $Bot 'run.ps1')`"", '-Force', '-Chain', ($Chain + 1)) | Out-Null
  }
}
