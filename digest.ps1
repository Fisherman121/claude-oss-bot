# Morning digest: summarises the last 24h to logs/digest.json and sends one short ntfy alert (daily at 08:45 IST).
param([switch]$DryRun)
$ErrorActionPreference = 'Stop'
$Bot = $PSScriptRoot
$utf8 = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
$env:GH_PROMPT_DISABLED = '1'
$env:GIT_TERMINAL_PROMPT = '0'

$cfg = Get-Content (Join-Path $Bot 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$LogDir = Join-Path $Bot 'logs'
$RunDir = Join-Path $env:TEMP "claude-oss-bot-digest-$PID"
$StateFile = Join-Path $Bot 'state.json'

# Load helpers from run.ps1 (Send-Alert, Read-State, Get-AgyQuota, Get-Ist, Invoke-GhJson, Write-Log); its main body does not run
$pe = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Bot 'run.ps1'), [ref]$null, [ref]$pe)
foreach ($f in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
  . ([scriptblock]::Create($f.Extent.Text))
}

function Test-InWindow($raw, [datetime]$cutoff) {
  if (-not $raw) { return $false }
  try {
    $dt = [datetime]::Parse([string]$raw)
    if ($dt.Kind -eq [DateTimeKind]::Unspecified) {
      $tz = [TimeZoneInfo]::FindSystemTimeZoneById([string]$cfg.timezone)
      $dt = [TimeZoneInfo]::ConvertTimeToUtc($dt, $tz)
    } else {
      $dt = $dt.ToUniversalTime()
    }
    return ($dt -ge $cutoff)
  } catch { return $false }
}

$cutoff = [DateTime]::UtcNow.AddHours(-24)
$state = Read-State
$prs = @($state.prs | Where-Object { $_ })

# 1) OSS PRs opened / closed (state.json + ledger.jsonl), merged (ledger.jsonl), and open PRs marked needs-you
$openedSet = @{}; $mergedSet = @{}; $closedSet = @{}
foreach ($p in $prs) {
  $u = [string]$p.url; if (-not $u) { $u = "$($p.repo)#$($p.issue)" }
  if (Test-InWindow $p.at $cutoff) { $openedSet[$u] = $true }
  if ([string]$p.state -eq 'CLOSED' -and (Test-InWindow $p.closedAt $cutoff)) { $closedSet[$u] = $true }
}
$ledgerFile = Join-Path $Bot 'ledger.jsonl'
foreach ($line in @(Get-Content $ledgerFile -Encoding UTF8 -ErrorAction SilentlyContinue)) {
  if (-not $line) { continue }
  try { $e = $line | ConvertFrom-Json } catch { continue }
  if (-not (Test-InWindow $e.at $cutoff)) { continue }
  $u = [string]$e.url; if (-not $u) { continue }
  switch ([string]$e.ev) {
    'pr'        { $openedSet[$u] = $true }
    'pr_merged' { $mergedSet[$u] = $true }
    'pr_closed' { $closedSet[$u] = $true }
  }
}
$needsYou = @($prs | Where-Object { [string]$_.state -eq 'OPEN' -and [string]$_.fb -eq 'needs-you' }).Count

$lines = @()
$lines += "OSS (24h): $($openedSet.Count) opened, $($mergedSet.Count) merged, $($closedSet.Count) closed"
$lines += "Needs you: $needsYou open PR$(if ($needsYou -ne 1) { 's' })"

# 2) Gemini quota left and Claude limit status
$aq = $null
if ($DryRun) {
  $af = Join-Path $LogDir 'agy-usage.json'
  if (Test-Path $af) { try { $aq = Get-Content $af -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
} else {
  if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory $LogDir | Out-Null }
  if (-not (Test-Path $RunDir)) { New-Item -ItemType Directory $RunDir | Out-Null }
  try { $aq = Get-AgyQuota } catch {} finally {
    if (Test-Path $RunDir) { Remove-Item $RunDir -Recurse -Force -ErrorAction SilentlyContinue }
  }
}
if ($aq -and @($aq.buckets).Count) {
  $groups = @($aq.buckets | ForEach-Object { [string]$_.group } | Where-Object { $_ } | Select-Object -Unique)
  $parts = @($aq.buckets | ForEach-Object {
    $w = if ([string]$_.window -match 'week') { 'weekly' } else { [string]$_.window }
    $pct = [int][math]::Floor([double]$_.remaining * 100 + 1e-9)
    if ($groups.Count -gt 1 -and $_.group) { "$($_.group) $w $pct%" } else { "$w $pct%" }
  })
  $lines += "Gemini quota: $($parts -join ', ')$(if ($aq.paused) { ' (paused)' })"
} else {
  $lines += 'Gemini quota: unavailable'
}

$claudeLine = 'Claude: available'
$limFile = Join-Path $LogDir 'claude-limit.json'
if (Test-Path $limFile) {
  try {
    $lim = Get-Content $limFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $until = [datetime]::Parse([string]$lim.until)
    if ((Get-Date) -lt $until) { $claudeLine = "Claude: limited until $($until.ToString('ddd HH:mm'))" }
  } catch {}
}
$lines += $claudeLine

# 3) Self-work PRs merged in the last 24h (up to 3 bullets with titles)
$selfMerged = @()
$selfRepo = [string]$cfg.selfRepo
if ($selfRepo) {
  $sj = Invoke-GhJson pr list -R $selfRepo --label self-work --state merged --search "merged:>=$($cutoff.ToString('yyyy-MM-dd'))" --limit 50 --json 'number,title,mergedAt'
  $selfMerged = @($sj | Where-Object { $_ -and (Test-InWindow $_.mergedAt $cutoff) } | Sort-Object { [datetime]::Parse([string]$_.mergedAt).ToUniversalTime() } -Descending)
}
$lines += "Self-work merged: $($selfMerged.Count)"
foreach ($sp in @($selfMerged | Select-Object -First 3)) {
  $t = ([string]$sp.title).Trim()
  if ($t.Length -gt 60) { $t = $t.Substring(0, 57) + '...' }
  $lines += "- #$($sp.number) $t"
}

$lines = @($lines | Select-Object -First 8)
if ($DryRun) {
  $lines | ForEach-Object { Write-Output $_ }
} else {
  $digest = [ordered]@{ at = (Get-Date).ToUniversalTime().ToString('o'); lines = $lines }
  [IO.File]::WriteAllText((Join-Path $LogDir 'digest.json'), ($digest | ConvertTo-Json -Depth 4), $utf8)
  Send-Alert 'OSS bot: morning digest' ($lines -join "`n") '' 'low' 'sunny'
  Write-Log "Digest written ($($lines.Count) lines)."
}
