# Ask the local Ollama model a question about a text file (or text). No Anthropic tokens used.
param(
  [string]$File,
  [string]$Text,
  [Parameter(Mandatory)][string]$Question,
  [int]$MaxChars = 60000
)
$ErrorActionPreference = 'Stop'
$cfg = Get-Content (Join-Path $PSScriptRoot 'config.json') -Raw | ConvertFrom-Json
if ($File) { $Text = Get-Content -LiteralPath $File -Raw }
if (-not $Text) { throw 'Give -File or -Text' }
if ($Text.Length -gt $MaxChars) { $Text = $Text.Substring(0, $MaxChars) + "`n[...truncated]" }

$body = @{
  model    = $cfg.ollamaModel
  stream   = $false
  think    = $false
  options  = @{ num_ctx = 32768; temperature = 0.2 }
  messages = @(
    @{ role = 'system'; content = 'You summarise technical text accurately and briefly. Answer only from the given text.' },
    @{ role = 'user'; content = "$Question`n`n---`n$Text" }
  )
} | ConvertTo-Json -Depth 6

try {
  $r = Invoke-RestMethod -Uri "$($cfg.ollamaUrl)/api/chat" -Method Post -Body ([Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json' -TimeoutSec 600
  $r.message.content
} catch {
  "LOCAL_MODEL_UNAVAILABLE: $($_.Exception.Message)"
  exit 1
}
