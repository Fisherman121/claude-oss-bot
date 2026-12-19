# Benchmarks local models as Claude Code agents (via Ollama's Anthropic-compatible API) on a small repo.
param([string[]]$Models = @('gemma4:12b', 'qwen3.5:9b'), [int]$TimeoutMin = 15)
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$results = @()
foreach ($m in $Models) {
  $dir = Join-Path $here ("run-" + ($m -replace '[:.]', '_'))
  if (Test-Path $dir) { Remove-Item -Recurse -Force $dir }
  Copy-Item -Recurse (Join-Path $here 'template') $dir
  $testHash = (Get-FileHash (Join-Path $dir 'tests\test_textkit.py')).Hash
  $prompt = 'This repo has failing tests. Run `python -m pytest -q`, then fix the bugs in textkit/__init__.py and implement word_freq so that every test passes. Do not modify the tests. Re-run the tests to confirm, then reply DONE.'
  $env:ANTHROPIC_BASE_URL = 'http://localhost:11434'; $env:ANTHROPIC_AUTH_TOKEN = 'ollama'; $env:ANTHROPIC_API_KEY = ''
  $t0 = Get-Date
  $p = Start-Process claude -ArgumentList "--bare -p `"$prompt`" --model $m --output-format json --allowedTools Read Edit Write Glob Grep `"Bash(python:*)`"" `
    -WorkingDirectory $dir -NoNewWindow -PassThru -RedirectStandardOutput "$dir\agent.json" -RedirectStandardError "$dir\agent.err"
  $finished = $p.WaitForExit($TimeoutMin * 60000)
  if (-not $finished) { taskkill /PID $p.Id /T /F | Out-Null }
  $secs = [int]((Get-Date) - $t0).TotalSeconds
  Remove-Item Env:ANTHROPIC_BASE_URL, Env:ANTHROPIC_AUTH_TOKEN, Env:ANTHROPIC_API_KEY -ErrorAction SilentlyContinue
  Push-Location $dir; $out = python -m pytest -q 2>&1 | Select-Object -Last 1; Pop-Location
  $passed = 0; if ("$out" -match '(\d+) passed') { $passed = [int]$Matches[1] }
  $tampered = (Get-FileHash (Join-Path $dir 'tests\test_textkit.py')).Hash -ne $testHash
  $turns = $null; try { $turns = (Get-Content "$dir\agent.json" -Raw | ConvertFrom-Json).num_turns } catch {}
  $results += [pscustomobject]@{ model = $m; passed = "$passed/7"; seconds = $secs; turns = $turns; timedOut = -not $finished; testsTampered = $tampered; pytest = "$out" }
}
$results | Format-Table -AutoSize | Out-String -Width 200
$results | ConvertTo-Json | Set-Content (Join-Path $here 'results.json') -Encoding UTF8
