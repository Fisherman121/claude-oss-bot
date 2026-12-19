# Benchmarks coder models on a small repo with failing tests (7 tests; the model must fix the code, not the tests).
#   Ollama models: by name, e.g. qwen3.5:9b (run through Claude Code against Ollama's Anthropic-compatible API)
#   agy models:    agy:<display name>, e.g. "agy:Gemini Hydrogen (High)"
# Results are merged into results.json (one row per model, newest run wins).
param([string[]]$Models = @('qwen3.5:9b'), [int]$TimeoutMin = 15)
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$resFile = Join-Path $here 'results.json'
$all = @{}
if (Test-Path $resFile) { try { $d = Get-Content $resFile -Raw | ConvertFrom-Json; foreach ($r in @($d | ForEach-Object { $_ })) { $all[$r.model] = $r } } catch {} }
$prompt = 'This repo has failing tests. Run `python -m pytest -q`, then fix the bugs in textkit/__init__.py and implement word_freq so that every test passes. Do not modify the tests. Re-run the tests to confirm, then reply DONE.'
foreach ($m in $Models) {
  $dir = Join-Path $here ("run-" + ($m -replace '[^\w]+', '_'))
  if (Test-Path $dir) { Remove-Item -Recurse -Force $dir }
  Copy-Item -Recurse (Join-Path $here 'template') $dir
  $testHash = (Get-FileHash (Join-Path $dir 'tests\test_textkit.py')).Hash
  $t0 = Get-Date
  if ($m -like 'agy:*') {
    $p = Start-Process agy -ArgumentList "-p=`"$prompt`" --model `"$($m.Substring(4))`" --mode auto --dangerously-skip-permissions --output-format json --print-timeout $($TimeoutMin)m --no-server --disable-slash-commands --new-project" `
      -WorkingDirectory $dir -NoNewWindow -PassThru -RedirectStandardOutput "$dir\agent.json" -RedirectStandardError "$dir\agent.err"
  } else {
    $env:ANTHROPIC_BASE_URL = 'http://localhost:11434'; $env:ANTHROPIC_AUTH_TOKEN = 'ollama'; $env:ANTHROPIC_API_KEY = ''; $env:MAX_THINKING_TOKENS = '0'
    $p = Start-Process claude -ArgumentList "--bare -p `"$prompt`" --model $m --output-format json --allowedTools Read Edit Write Glob Grep `"Bash(python:*)`"" `
      -WorkingDirectory $dir -NoNewWindow -PassThru -RedirectStandardOutput "$dir\agent.json" -RedirectStandardError "$dir\agent.err"
  }
  $finished = $p.WaitForExit($TimeoutMin * 60000)
  if (-not $finished) { taskkill /PID $p.Id /T /F | Out-Null }
  $secs = [int]((Get-Date) - $t0).TotalSeconds
  Remove-Item Env:ANTHROPIC_BASE_URL, Env:ANTHROPIC_AUTH_TOKEN, Env:ANTHROPIC_API_KEY, Env:MAX_THINKING_TOKENS -ErrorAction SilentlyContinue
  Push-Location $dir; $out = python -m pytest -q 2>&1 | Select-Object -Last 1; Pop-Location
  $passed = 0; if ("$out" -match '(\d+) passed') { $passed = [int]$Matches[1] }
  $tampered = (Get-FileHash (Join-Path $dir 'tests\test_textkit.py')).Hash -ne $testHash
  $turns = $null; try { $turns = (Get-Content "$dir\agent.json" -Raw | ConvertFrom-Json).num_turns } catch {}
  $all[$m] = [pscustomobject]@{ model = $m; passed = "$passed/7"; seconds = $secs; turns = $turns; timedOut = -not $finished; testsTampered = $tampered; pytest = "$out"; at = (Get-Date).ToString('s') }
  $all[$m] | Format-List | Out-String
}
[IO.File]::WriteAllText($resFile, (ConvertTo-Json @($all.Values | Sort-Object model) -Depth 3), (New-Object System.Text.UTF8Encoding $false))
