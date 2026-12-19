# Rollback: removes the scheduled task and RTK hook for this folder. Keeps logs/state unless -Purge.
param([switch]$Purge)
$bot = $PSScriptRoot
Unregister-ScheduledTask -TaskName 'ClaudeOssBot' -Confirm:$false -ErrorAction SilentlyContinue
Write-Host 'Scheduled task removed.'
Push-Location $bot; try { rtk init --uninstall } catch { Write-Host 'rtk not found; skip.' } finally { Pop-Location }
if ($Purge) { Remove-Item -Recurse -Force (Join-Path $bot 'work'), (Join-Path $bot 'runs') -ErrorAction SilentlyContinue; Write-Host 'Work and run folders deleted.' }
Write-Host 'Optional: winget uninstall rtk-ai.rtk ; winget uninstall Ollama.Ollama ; gh auth logout'
Write-Host 'Your forks created by the bot remain on GitHub (gh repo list --fork).'
