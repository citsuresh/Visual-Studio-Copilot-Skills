<#
.SYNOPSIS
    Offline test: loading AgentCursor.ps1 leaves the caller's variables alone. Changes no cursor or window.
#>
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\..\ui-interaction\scripts\AgentCursor.ps1'
$names = 'Session', 'Kind', 'Restore', 'Show', 'Mode', 'Seconds'
$failed = 0
function Check($ok, $what) { if ($ok) { "PASS $what" } else { "FAIL $what"; $script:failed++ } }
foreach ($n in $names) { Set-Variable -Name $n -Value "mine-$n" }
. $script
foreach ($n in $names) { Check ((Get-Variable -Name $n -ValueOnly) -eq "mine-$n") "dot-sourcing keeps `$$n" }
$restore = [pscustomobject]@{ Restored = $true }
Check ($restore.Restored) 'a result object can be assigned to $restore'
$parameters = (Get-Command $script).Parameters
foreach ($n in $names) { Check (@($parameters.Values | Where-Object { $_.Aliases -contains $n }).Count -eq 1) "command line still accepts -$n" }
"$failed failed"
exit ([int]($failed -gt 0))
