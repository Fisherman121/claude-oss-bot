# Backlog harvester: reads the last 24 hours of logs/bot.log, groups recurring errors, asks the local
# model for a probable cause, and files up to 3 GitHub issues labelled self-work and harvested.
#   -DryRun        : print the proposed issues instead of creating labels or issues
#   -LogPath PATH  : read a different log file instead of logs/bot.log
param([switch]$DryRun, [string]$LogPath = '')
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
if (-not $LogPath) { $LogPath = Join-Path $LogDir 'bot.log' }

# Load run.ps1 helpers (Get-Ist, Write-Log, Invoke-Gh, Invoke-GhJson, Invoke-SmallLlm) without running its main body
$pe = $null; $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Bot 'run.ps1'), [ref]$null, [ref]$pe)
foreach ($f in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) { . ([scriptblock]::Create($f.Extent.Text)) }

$Repo = [string]$cfg.selfRepo
$script:curRepo = "$Repo (harvest)"

function Write-Info([string]$msg) { if ($DryRun) { Write-Host $msg } else { Write-Log $msg } }

function Test-ErrorLine([string]$msg) {
  if ($msg -cmatch '\bERROR\b') { return $true }
  if ($msg -match '(?i)(timed out|not parseable|exception calling|\b\w*exceptions?\b)') { return $true }
  if (($msg -match '(?i)\bfailed\b') -and ($msg -notmatch '(?i)\b0\s+failed\b')) { return $true }
  return $false
}

function ConvertTo-NormalizedMessage([string]$msg) {
  $s = $msg
  $s = $s -replace 'https?://\S+', ''
  $s = $s -replace '[A-Za-z]:\\[^\s"'',;()]+', ''
  $s = $s -replace '(?<!\w)/[\w.\-/]+', ''
  $s = $s -replace '\b[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:#\d+)?\b', ''
  $s = $s -replace '\b0x[0-9a-fA-F]+\b', ''
  $s = $s -replace '#\d+\b', ''
  $s = $s -replace '\b\d+(?:[hms]\d*)+\b', ''
  $s = $s -replace '\b\d+(?:\.\d+)?[smhd]?\b', ''
  $s = $s -replace '\s+', ' '
  $s = $s.Trim(" `t`r`n.,:;-")
  if (-not $s) { return $msg.Trim() }
  return $s
}

function Format-IssueTitle([string]$norm) {
  $s = ($norm -replace '[\r\n]+', ' ').Trim()
  if (-not $s) { $s = 'Recurring log error' }
  if ($s.Length -gt 115) { $s = $s.Substring(0, 112).TrimEnd() + '...' }
  return "Bug: $s"
}

function Get-ProbableCause($group) {
  $ex = @($group.examples) -join "`n"
  $prompt = "You diagnose recurring errors from a Windows PowerShell automation bot log (claude-oss-bot). " +
    "Give one concise single-line probable cause for the error below. Reply with JSON only: {`"cause`": `"<one line>`"}`n`n" +
    "Normalized message: $($group.norm)`nOccurrences (last 24h): $($group.count)`nExample log lines:`n$ex"
  $raw = Invoke-SmallLlm $prompt
  if (-not $raw) { return 'Unknown (local model unavailable)' }
  try {
    $j = $raw | ConvertFrom-Json
    $c = ([string]$j.cause -replace '[\r\n]+', ' ').Trim()
    if ($c) { return $c }
  } catch {}
  return 'Unknown (unparseable model response)'
}

if (-not (Test-Path $LogPath)) {
  Write-Info "Harvest: log file not found: $LogPath"
  exit 0
}

$cutoff = (Get-Ist).AddHours(-24)
$lineRx = '^(?<ts>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) IST\s+(?<msg>.*)$'
$hits = @(Get-Content -Path $LogPath -Encoding UTF8 | ForEach-Object {
  if ($_ -match $lineRx) {
    $ts = [datetime]::MinValue
    $okTs = [datetime]::TryParseExact($Matches['ts'], 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$ts)
    if ($okTs -and $ts -ge $cutoff -and (Test-ErrorLine $Matches['msg'])) {
      $norm = ConvertTo-NormalizedMessage $Matches['msg']
      [pscustomobject]@{ key = $norm.ToLowerInvariant(); norm = $norm; raw = $_ }
    }
  }
} | Where-Object { $_ })

if (-not $hits.Count) {
  Write-Info 'Harvest: no matching error lines in the last 24 hours.'
  exit 0
}

$groups = @($hits | Group-Object key | ForEach-Object {
  [pscustomobject]@{
    count    = $_.Count
    norm     = $_.Group[0].norm
    examples = @($_.Group | Select-Object -ExpandProperty raw -Unique | Select-Object -First 3)
  }
} | Sort-Object @{ Expression = 'count'; Descending = $true }, @{ Expression = 'norm'; Descending = $false })

$top = @($groups | Select-Object -First 5)
Write-Info "Harvest: $($hits.Count) error line(s) across $($groups.Count) group(s); inspecting top $($top.Count)."

# Existing open + closed issue titles for case-insensitive dedupe
$existing = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$allIssues = Invoke-GhJson issue list -R $Repo --state all --limit 500 --json 'title'
if ($null -eq $allIssues -and -not $DryRun) { throw "Could not list existing issues in $Repo" }
if ($null -eq $allIssues -and $DryRun) { Write-Host 'Harvest: warning - could not list existing issues; duplicate check skipped.' }
foreach ($it in @($allIssues | Where-Object { $_ -and $_.title })) { [void]$existing.Add(([string]$it.title).Trim()) }

$created = 0
$labelReady = $false
foreach ($g in $top) {
  $title = Format-IssueTitle $g.norm
  $cause = Get-ProbableCause $g
  if ($existing.Contains($title)) {
    Write-Info "Harvest: skip (exists): $title (count=$($g.count))"
    continue
  }
  if ($created -ge 3) {
    Write-Info "Harvest: limit reached (3); skip: $title (count=$($g.count))"
    continue
  }
  $exText = @($g.examples) -join "`n"
  $body = "Harvested from the last 24 hours of ``logs/bot.log``.`n`n- **Occurrences:** $($g.count)`n- **Probable cause:** $cause`n`n### Example log lines`n```````n$exText`n``````"
  if ($DryRun) {
    Write-Host ''
    Write-Host "=== DRY RUN ISSUE $($created + 1) ==="
    Write-Host "Title:  $title"
    Write-Host 'Labels: self-work, harvested'
    Write-Host $body
  } else {
    if (-not $labelReady) {
      $null = Invoke-Gh label create 'harvested' --color 'd93f0b' --description 'Harvested from bot.log errors' --force -R $Repo
      $null = Invoke-Gh label create 'self-work' --color '0e8a16' --description 'Backlog for the self-work mode' --force -R $Repo
      $labelReady = $true
    }
    $bf = [IO.Path]::GetTempFileName()
    try {
      [IO.File]::WriteAllText($bf, $body, $utf8)
      $url = Invoke-Gh issue create -R $Repo --title $title --body-file $bf --label 'self-work,harvested'
      if (-not $url) { throw "gh issue create failed for: $title" }
      Write-Log "Harvest: created $(($url -split "`n")[-1].Trim()) ($title)"
    } finally {
      Remove-Item -Path $bf -Force -ErrorAction SilentlyContinue
    }
  }
  [void]$existing.Add($title)
  $created++
}

Write-Info "Harvest: done ($created issue(s) $(if ($DryRun) { 'would be created' } else { 'created' }))."
