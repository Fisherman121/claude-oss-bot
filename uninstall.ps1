# Rollback: stops and removes every scheduled task of the bot (the dashboard's node process ends with its task).
# Keeps logs/state unless -Purge. gemini.key and ntfy.topic are never deleted.
param([switch]$Purge)
$bot = $PSScriptRoot
foreach ($t in 'ClaudeOssBot', 'ClaudeOssBotPrefetch', 'ClaudeOssBotDashboard', 'ClaudeOssBotSelfWork', 'ClaudeOssBotSelfMerge') {
  Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
  Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
}
Write-Host 'Scheduled tasks stopped and removed (dashboard included).'
if ($Purge) {
  $paths = 'work', 'runs', 'selfwork', 'logs', 'state.json', 'state.json.bak', 'pending.json', 'pending.json.bak', 'ready.json', 'ready.json.bak',
    'repo-cache.json', 'velocity-cache.json', 'ledger.jsonl'
  foreach ($p in $paths) { Remove-Item -Recurse -Force (Join-Path $bot $p) -ErrorAction SilentlyContinue }
  Get-ChildItem $env:LOCALAPPDATA -Directory -Filter 'claude-oss-bot-*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
  Write-Host 'Work folders, logs, state, queues and caches deleted (gemini.key and ntfy.topic kept).'
}
Write-Host 'Optional: winget uninstall Ollama.Ollama ; gh auth logout'
Write-Host 'Your forks created by the bot remain on GitHub (gh repo list --fork).'
