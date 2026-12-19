# Tests a coder model and, if it passes, adds it to the bot's coder list (config.json "coders").
#   .\add-model.ps1 qwen3-coder:14b                  # Ollama model (pulled first if missing)
#   .\add-model.ps1 "agy:Gemini Hydrogen (High)"     # model available through agy (see: agy models)
#   .\add-model.ps1 <model> -Primary                 # also make it the first coder
#   .\add-model.ps1 <model> -Force                   # add even if the benchmark is not passed
# Pass mark: all 7 benchmark tests pass and the tests were not edited.
param([Parameter(Mandatory)][string]$Model, [switch]$Primary, [switch]$Force, [int]$TimeoutMin = 15)
$ErrorActionPreference = 'Stop'
$bot = $PSScriptRoot
$cfgFile = Join-Path $bot 'config.json'

if ($Model -like 'agy:*') {
  $names = @(& agy models 2>$null | ForEach-Object { ($_ -split "`t")[-1].Trim() })
  if ($names -notcontains $Model.Substring(4)) { throw "agy has no model '$($Model.Substring(4))'. Available: $($names -join ', ')" }
} else {
  $have = @(& ollama list 2>$null | Select-Object -Skip 1 | ForEach-Object { ($_ -split '\s+')[0] })
  if ($have -notcontains $Model) { Write-Host "Pulling $Model ..."; & ollama pull $Model; if ($LASTEXITCODE) { throw "ollama pull $Model failed" } }
}

Write-Host "Benchmarking $Model (up to $TimeoutMin min) ..."
& (Join-Path $bot 'bench\bench.ps1') -Models $Model -TimeoutMin $TimeoutMin | Out-Host
$r = @(Get-Content (Join-Path $bot 'bench\results.json') -Raw | ConvertFrom-Json | ForEach-Object { $_ } | Where-Object { $_.model -eq $Model })[0]
$ok = $r -and $r.passed -eq '7/7' -and -not $r.testsTampered -and -not $r.timedOut
Write-Host "Result: $($r.passed) tests, $($r.seconds)s, tampered=$($r.testsTampered), timedOut=$($r.timedOut) -> $(if ($ok) { 'PASS' } else { 'FAIL' })"
if (-not $ok -and -not $Force) { Write-Host 'Not added (use -Force to add anyway).'; exit 1 }

$raw = [IO.File]::ReadAllText($cfgFile).TrimStart([char]0xFEFF)
$cfg = $raw | ConvertFrom-Json
if (@($cfg.coders) -notcontains $Model) { $cfg.coders = @($cfg.coders) + $Model; Write-Host "Added $Model to coders: $($cfg.coders -join ' -> ')" } else { Write-Host "$Model is already a coder." }
if ($Primary) { if ($cfg.PSObject.Properties.Name -contains 'primaryCoder') { $cfg.primaryCoder = $Model } else { $cfg | Add-Member primaryCoder $Model }; Write-Host "Primary coder: $Model" }
[IO.File]::WriteAllText($cfgFile, ($cfg | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding $true))
