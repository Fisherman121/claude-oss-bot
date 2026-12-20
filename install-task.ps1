# Registers the "ClaudeOssBot" scheduled task.
# Fires hourly at :00 (continuous mode chains runs that made progress); caps live in config.json.
# Also registers the prefetch, dashboard and self-work tasks; uninstall.ps1 removes all of them.
$ErrorActionPreference = 'Stop'
$bot = $PSScriptRoot
$taskName = 'ClaudeOssBot'

if ((Get-TimeZone).Id -ne 'India Standard Time') {
  Write-Warning 'System time zone is not IST: trigger times below are local; run.ps1 still computes windows in IST.'
}

$ps = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$action = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" `
  -Argument "--headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$bot\run.ps1`"" -WorkingDirectory $bot

$times = 0..23 | ForEach-Object { '{0:00}:00' -f $_ }   # 2-h windows anchored at 19:00: start + retry 1 h later
$triggers = $times | ForEach-Object { New-ScheduledTaskTrigger -Daily -At $_ }

$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew `
  -ExecutionTimeLimit (New-TimeSpan -Minutes 115) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -WakeToRun `
  -RestartCount 2 -RestartInterval (New-TimeSpan -Minutes 10)

# Runs as you, only while you are signed in (needs your gh and Claude credentials; no password stored).
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $triggers -Settings $settings -Principal $principal `
  -Description "Claude OSS contribution bot (hourly). See $bot\README.md" -Force | Out-Null

$t = Get-ScheduledTask -TaskName $taskName
"Registered '$taskName' (state: $($t.State)). Next run: $((Get-ScheduledTaskInfo -TaskName $taskName).NextRunTime)"

# Prefetch at :35 each hour: a dry run (discovery + triage, no coding, no PR) so the :00 run starts from a warm queue.
$pAction = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" `
  -Argument "--headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$bot\run.ps1`" -Prefetch" -WorkingDirectory $bot
$pTriggers = 0..23 | ForEach-Object { New-ScheduledTaskTrigger -Daily -At ('{0:00}:35' -f $_) }
$pSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 20) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName 'ClaudeOssBotPrefetch' -Action $pAction -Trigger $pTriggers -Settings $pSettings -Principal $principal `
  -Description 'OSS bot prefetch: discovery and triage at :35 (dry run)' -Force | Out-Null
"Registered 'ClaudeOssBotPrefetch' (hourly at :35)."


# Dashboard (http://localhost:7777): starts at logon; a 5-minute trigger restarts it if it ever stops.
# Headless conhost: no console window, so it cannot be closed by accident.
$node = (Get-Command node.exe).Source
$dAction = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" -Argument "--headless `"$node`" server.js" -WorkingDirectory "$bot\dashboard"
$dTriggers = @((New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"),
  (New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 5)))
$dSettings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries `
  -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName 'ClaudeOssBotDashboard' -Action $dAction -Trigger $dTriggers -Settings $dSettings -Principal $principal `
  -Description 'OSS bot dashboard on http://localhost:7777' -Force | Out-Null
"Registered 'ClaudeOssBotDashboard' (http://localhost:7777)."

# Self-work mode (the coders improve this project): on demand (dashboard button / chat), and Claude's merge pass every morning.
$sAction = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" `
  -Argument "--headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$bot\self-work.ps1`"" -WorkingDirectory $bot
$sSettings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 6) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName 'ClaudeOssBotSelfWork' -Action $sAction -Settings $sSettings -Principal $principal `
  -Description 'OSS bot self-work: free coders improve the bot itself (on demand)' -Force | Out-Null
$mAction = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" `
  -Argument "--headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$bot\self-work.ps1`" -Morning" -WorkingDirectory $bot
Register-ScheduledTask -TaskName 'ClaudeOssBotSelfMerge' -Action $mAction -Trigger (New-ScheduledTaskTrigger -Daily -At '08:30') -Settings $sSettings -Principal $principal `
  -Description 'OSS bot self-work: Claude merges the Helium-approved PRs each morning' -Force | Out-Null
"Registered 'ClaudeOssBotSelfWork' (on demand) and 'ClaudeOssBotSelfMerge' (daily 08:30)."

# Morning digest: sends one short ntfy summary and updates the dashboard card daily at 08:45.
$digAction = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" `
  -Argument "--headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$bot\digest.ps1`"" -WorkingDirectory $bot
$digSettings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName 'ClaudeOssBotDigest' -Action $digAction -Trigger (New-ScheduledTaskTrigger -Daily -At '08:45') -Settings $digSettings -Principal $principal `
  -Description 'OSS bot morning digest: ntfy summary and dashboard card daily at 08:45' -Force | Out-Null
"Registered 'ClaudeOssBotDigest' (daily 08:45)."
