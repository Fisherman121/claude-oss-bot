$ErrorActionPreference = "Continue"
function Get-One { param($x) return $x }
$obj = [pscustomobject]@{ file = "a.py" }
$arr = @($obj)
$out = Get-One $arr
"Test1 (function return 1-elem): Count=$($out.Count), Type=$($out.GetType())"