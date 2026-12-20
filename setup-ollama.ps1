# One-off: resumable Ollama download + silent install + model pull. Logs to logs\setup-ollama.log.
$ErrorActionPreference = 'Continue'
$bot = $PSScriptRoot
$log = Join-Path $bot 'logs\setup-ollama.log'
function L($m) { Add-Content $log ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $m) }
$cfg = Get-Content (Join-Path $bot 'config.json') -Raw | ConvertFrom-Json
$dir = Join-Path $env:LOCALAPPDATA 'claude-oss-bot-dl'; New-Item -ItemType Directory -Force $dir | Out-Null
$exe = Join-Path $dir 'OllamaSetup.exe'
$url = 'https://github.com/ollama/ollama/releases/download/v0.40.24/OllamaSetup.exe'
$expected = 2080988552

function Find-Ollama { $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User'); (Get-Command ollama -ErrorAction SilentlyContinue).Source }

if (-not (Find-Ollama)) {
  for ($i = 0; $i -lt 50; $i++) {
    if ((Test-Path $exe) -and (Get-Item $exe).Length -ge $expected) { break }
    L "Downloading (attempt $($i+1))..."
    & curl.exe -L -sS -C - --retry 5 --retry-delay 10 -o $exe $url
    Start-Sleep 5
  }
  if ((Get-Item $exe).Length -lt $expected) { L 'Download incomplete; giving up.'; exit 1 }
  $sig = Get-AuthenticodeSignature $exe
  L "Signature: $($sig.Status) $($sig.SignerCertificate.Subject)"
  if ($sig.Status -ne 'Valid') { L 'Installer signature not valid; not installing.'; exit 1 }
  L 'Installing...'
  Start-Process $exe -ArgumentList '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES' -Wait
  Start-Sleep 15
}
$o = Find-Ollama
if (-not $o) { L 'ollama not found after install.'; exit 1 }
L "Ollama: $(& $o --version 2>&1)"
for ($i = 0; $i -lt 30; $i++) { try { Invoke-RestMethod "$($cfg.ollamaUrl)/api/tags" -TimeoutSec 5 | Out-Null; break } catch { if ($i -eq 0) { Start-Process $o -ArgumentList 'serve' -WindowStyle Hidden }; Start-Sleep 5 } }
for ($i = 0; $i -lt 20; $i++) {
  L "Pulling $($cfg.ollamaModel) (attempt $($i+1))..."
  & $o pull $cfg.ollamaModel 2>&1 | Select-Object -Last 1 | ForEach-Object { L $_ }
  if ((& $o list) -match [regex]::Escape($cfg.ollamaModel)) { break }
  Start-Sleep 30
}
$test = & powershell -NoProfile -File (Join-Path $bot 'ask-local.ps1') -Text 'The quick brown fox jumps over the lazy dog.' -Question 'Which animal jumps? One word.'
L "Smoke test answer: $test"
L 'Done.'
Remove-Item $exe -ErrorAction SilentlyContinue

# Ollama server settings the bot relies on (64k context for the coder, flash attention, 8-bit KV cache to fit 12 GB VRAM).
# User-level, so they survive reboots; restart Ollama after the first run of this script.
foreach ($kv in @(@('OLLAMA_CONTEXT_LENGTH', '65536'), @('OLLAMA_FLASH_ATTENTION', '1'), @('OLLAMA_KV_CACHE_TYPE', 'q8_0'))) {
  if ([Environment]::GetEnvironmentVariable($kv[0], 'User') -ne $kv[1]) { [Environment]::SetEnvironmentVariable($kv[0], $kv[1], 'User'); Write-Host "Set $($kv[0])=$($kv[1]) (restart Ollama to apply)." }
}
