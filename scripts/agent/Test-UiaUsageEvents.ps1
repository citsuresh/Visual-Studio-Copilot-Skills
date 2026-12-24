# Purpose: offline tests of the numeric-only UIA event collector; no desktop reads or subscriptions.
# Parameters: Script selects the diagnostic source. Read-only except Add-Type in this process.
param([string]$Script)
$ErrorActionPreference = 'Stop'
if (-not $Script) { $Script = Join-Path $PSScriptRoot 'Watch-UiaSessionCost.ps1' }
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($Script, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$function = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Initialize-UiaUsageEvents' }, $true)
if (-not $function) { throw 'Event collector initializer is missing.' }
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. ([scriptblock]::Create($function.Extent.Text))
Initialize-UiaUsageEvents
$collector = New-Object UiaUsageEvents
try {
    foreach ($value in @('1.8', '0', '2.50')) {
        $args = New-Object System.Windows.Automation.AutomationPropertyChangedEventArgs([System.Windows.Automation.AutomationElement]::NameProperty, '', $value)
        $collector.HandleName($null, $args)
    }
    foreach ($value in @('private text', 'Session cost 99', 'Response 1: 2 credits', '-1', 'NaN', "2`n", '999999999999999999999999999999999999999')) {
        $args = New-Object System.Windows.Automation.AutomationPropertyChangedEventArgs([System.Windows.Automation.AutomationElement]::NameProperty, '', $value)
        $collector.HandleName($null, $args)
    }
    $args = New-Object System.Windows.Automation.AutomationPropertyChangedEventArgs([System.Windows.Automation.AutomationElement]::AutomationIdProperty, '', '77')
    $collector.HandleName($null, $args)
    $seen = @(); $entry = ''
    while ($collector.Events.TryDequeue([ref]$entry)) { $seen += $entry }
    if (($seen -join ',') -cne 'name:1.8,name:0,name:2.50') { throw 'Numeric Name event filtering failed.' }
    $collector.HandleText($null, $null)
    $collector.HandleStructure($null, $null)
    if (-not $collector.Events.TryDequeue([ref]$entry) -or $entry -ne 'text') { throw 'Text event classification failed.' }
    if (-not $collector.Events.TryDequeue([ref]$entry) -or $entry -ne 'structure') { throw 'Structure event classification failed.' }
} finally { $collector.Dispose() }
$collector.Dispose()
Write-Output 'PASS: numeric-only Name filtering, unrelated property rejection, text/structure classification and unbound cleanup'
