$PSVersionTable.PSVersion.ToString()
$x = @("[{\"a\":1},{\"a\":2}]")
"pipe: $($x | ConvertFrom-Json)"
"typeof: $($x | ConvertFrom-Json -is [array])"
"wrapped: $(@(@($x | ConvertFrom-Json)).Count)"