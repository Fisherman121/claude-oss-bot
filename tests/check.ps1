# All checks a change to this project must pass (self-work PRs, merges, manual edits):
# PowerShell parse, JSON validity, unit tests, dashboard server syntax and a dashboard build. Exit code 0 = all passed.
param([switch]$SkipBuild)
$ErrorActionPreference = 'Continue'
$Root = Split-Path $PSScriptRoot -Parent
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
$fails = @()
function Step([string]$name, [bool]$ok, [string]$detail = '') { if ($ok) { Write-Host "ok    $name" } else { Write-Host "FAIL  $name $detail"; $script:fails += $name } }

$ps = Get-ChildItem $Root -Recurse -Filter *.ps1 | Where-Object { $_.FullName -notmatch '\\(node_modules|\.venv|bench\\run-[^\\]+|bench\\replay|work|selfwork|runs|backups)\\' }
foreach ($f in $ps) { $e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e); Step "parse $($f.FullName.Substring($Root.Length + 1))" ($e.Count -eq 0) "$($e.Count) error(s): $(@($e | Select-Object -First 2 | ForEach-Object { "$($_.Message) @$($_.Extent.StartLineNumber)" }) -join '; ')" }
foreach ($j in 'config.json', 'local-coder-settings.json', 'dashboard\package.json') {
  $p = Join-Path $Root $j; if (Test-Path $p) { $ok = $true; try { $null = Get-Content $p -Raw | ConvertFrom-Json } catch { $ok = $false }; Step "json $j" $ok }
}
$out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'unit.ps1') 2>&1
$out | Where-Object { "$_" -match '^FAIL' } | ForEach-Object { Write-Host "      $_" }
Step 'unit tests' ($LASTEXITCODE -eq 0) ("$($out | Select-Object -Last 1)")
& node --check (Join-Path $Root 'dashboard\server.js') 2>&1 | Out-Null; Step 'dashboard server syntax' ($LASTEXITCODE -eq 0)
if (-not $SkipBuild) {
  $dash = Join-Path $Root 'dashboard'
  if (-not (Test-Path (Join-Path $dash 'node_modules'))) { Push-Location $dash; & npm ci --no-audit --no-fund --prefer-offline 2>&1 | Out-Null; Pop-Location }
  $outDir = Join-Path $env:TEMP "oss-check-dist-$(Get-Random)"
  Push-Location $dash; $b = & npx vite build --outDir $outDir --emptyOutDir 2>&1; $code = $LASTEXITCODE; Pop-Location
  Step 'dashboard build' ($code -eq 0) ("$($b | Select-Object -Last 3)")
  Remove-Item -Recurse -Force $outDir -ErrorAction SilentlyContinue
}
Write-Host ''
if ($fails.Count) { Write-Host "CHECKS FAILED: $($fails -join ', ')"; exit 1 } else { Write-Host 'ALL CHECKS PASSED'; exit 0 }
