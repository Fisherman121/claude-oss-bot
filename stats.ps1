# Funnel summary from ledger.jsonl + state.json:  .\stats.ps1  [-Days 7]
param([int]$Days = 7)
$Bot = $PSScriptRoot
$cut = (Get-Date).AddDays(-$Days)
$ev = @(Get-Content (Join-Path $Bot 'ledger.jsonl') -ErrorAction SilentlyContinue | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} } |
    Where-Object { $_ -and [datetime]$_.at -gt $cut -and [string]$_.source -ne 'replay' })   # replay-benchmark rows are not production
$st = Get-Content (Join-Path $Bot 'state.json') -Raw | ConvertFrom-Json

"=== Last $Days days ==="
"Plans: $(@($ev | ? ev -eq 'plan').Count)  (feasible: $(@($ev | ? { $_.ev -eq 'plan' -and $_.feasible }).Count))"
""
"Coder attempts by model:"
$ev | ? ev -eq 'coder' | Group-Object model | ForEach-Object {
  $ok = @($_.Group | ? ok).Count
  "  {0,-28} tries={1,3}  ok={2,3}  rate={3,4:P0}  avg={4,4}s" -f $_.Name, $_.Count, $ok, ($ok / [Math]::Max(1, $_.Count)), [int](($_.Group | Measure-Object seconds -Average).Average)
}
""
"Coder attempts by source / language:"
$ev | ? ev -eq 'coder' | Group-Object source, lang | ForEach-Object { "  {0,-34} tries={1,3}  ok={2,3}" -f $_.Name, $_.Count, @($_.Group | ? ok).Count }
""
"Review verdicts by kind:"
$ev | ? ev -eq 'review' | Group-Object kind | ForEach-Object { "  {0,-12} ready={1,3}  declined={2,3}" -f $_.Name, @($_.Group | ? status -eq 'ready').Count, @($_.Group | ? status -ne 'ready').Count }
""
"PRs (all time) by kind and state:"
@($st.prs) | Group-Object { if ($_.kind) { $_.kind } else { 'issue' } } | ForEach-Object {
  $g = $_.Group
  "  {0,-12} total={1,3}  open={2,3}  merged={3,3}  closed={4,3}" -f $_.Name, $g.Count, @($g | ? state -eq 'OPEN').Count, @($g | ? state -eq 'MERGED').Count, @($g | ? state -eq 'CLOSED').Count
}
$closed = @($st.prs | ? { $_.state -eq 'MERGED' -or ($_.state -eq 'CLOSED' -and -not $_.selfClosed) })   # the bot's own stale-closes are not maintainer decisions
if ($closed.Count) { "Merge rate of decided PRs: {0:P0} ({1}/{2})" -f (@($closed | ? state -eq 'MERGED').Count / $closed.Count), @($closed | ? state -eq 'MERGED').Count, $closed.Count }
