<#
.SYNOPSIS
    Learn or replay an English Visual Studio Help/About navigation smoke test.
.DESCRIPTION
    Parameters: TargetPid and HostPid identify distinct VS instances; Mode selects
    Learn or Reuse. MapScript, CursorScript and DatabasePath select local helpers/store.
    Modifies: the selected UI-map database and the target's temporary menu/dialog state.
    Restores user focus; never touches chat, trust prompts, preferences or documents.
    Reuse plans from the persistent database without adding nodes or edges.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][int]$TargetPid,
    [Parameter(Mandatory)][int]$HostPid,
    [ValidateSet('Learn', 'Reuse')][string]$Mode = 'Reuse',
    [string]$MapScript,
    [string]$CursorScript,
    [string]$DatabasePath,
    [string]$AppId = 'microsoft.visualstudio.insiders.help-about',
    [string]$AboutWindowName = 'Visual Studio 2026'
)

$ErrorActionPreference = 'Stop'
if (-not $MapScript) { $MapScript = Join-Path $env:USERPROFILE '.copilot\skills\ui-map\scripts\ui_map.py' }
if (-not $CursorScript) { $CursorScript = Join-Path $env:USERPROFILE '.copilot\skills\ui-interaction\scripts\AgentCursor.ps1' }
if (-not $DatabasePath) { $DatabasePath = Join-Path $env:USERPROFILE '.copilot\ui-maps\ui-maps.db' }
if ($TargetPid -eq $HostPid) { throw 'Target and hosting VS must be different instances.' }
foreach ($path in @($MapScript, $CursorScript)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing helper: $path" }
}
$target = Get-Process -Id $TargetPid -ErrorAction Stop
$hostProcess = Get-Process -Id $HostPid -ErrorAction Stop
if ($target.ProcessName -ne 'devenv' -or $hostProcess.ProcessName -ne 'devenv') { throw 'Both PIDs must identify Visual Studio.' }
$targetHandle = $target.MainWindowHandle
if ($targetHandle -eq [IntPtr]::Zero) { throw 'Target has no main window.' }
$version = $target.MainModule.FileVersionInfo.ProductVersion
$context = @{ productVersion = $version; menuLanguage = 'en' }
$contextJson = ConvertTo-Json -InputObject $context -Compress
$previousDatabase = $env:COPILOT_UI_MAP_DB
$env:COPILOT_UI_MAP_DB = $DatabasePath
$navigationMode = $Mode
. $CursorScript
$Mode = $navigationMode
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$script:ExecutorCalls = 0
$script:LastStamp = Get-AgentInputStamp
$script:LastPoint = Get-AgentPointerPosition
$script:HeldHandle = $targetHandle
$script:OpenedDialog = $null
$script:Steps = @()

function Invoke-MapCli([string[]]$Arguments) {
    $inputJson = ConvertTo-Json -InputObject (@($MapScript) + $Arguments) -Compress
    $text = $inputJson | & python -c "import json,runpy,sys; a=json.load(sys.stdin); sys.argv=a; runpy.run_path(a[0],run_name='__main__')"
    if ($LASTEXITCODE -ne 0) { throw "UI-map command failed: $($Arguments[0])" }
    return ($text | Out-String | ConvertFrom-Json)
}

function Find-Control([string]$Name, $Type) {
    $pidCondition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $TargetPid)
    $nameCondition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $Name)
    $typeCondition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, $Type)
    $condition = [System.Windows.Automation.AndCondition]::new([System.Windows.Automation.Condition[]]@($pidCondition, $nameCondition, $typeCondition))
    $roots = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $pidCondition)
    $found = @()
    foreach ($root in $roots) {
        if ($root.Current.Name -ceq $Name -and $root.Current.ControlType -eq $Type) { $found += $root }
        $matches = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
        foreach ($match in $matches) { $found += $match }
    }
    $found = @($found | Where-Object { $_.Current.IsEnabled -and -not $_.Current.IsOffscreen })
    if ($found.Count -gt 1) { throw "Ambiguous control: $Name" }
    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

function Get-State([string]$Expected) {
    $script:ExecutorCalls++
    $dialog = Find-Control $AboutWindowName ([System.Windows.Automation.ControlType]::Window)
    $about = Find-Control 'About Microsoft Visual Studio' ([System.Windows.Automation.ControlType]::MenuItem)
    $help = Find-Control 'Help' ([System.Windows.Automation.ControlType]::MenuItem)
    if ($Expected -eq 'about' -and $dialog) {
        $ok = Find-Control 'OK' ([System.Windows.Automation.ControlType]::Button)
        $versionButton = Find-Control 'Copy version' ([System.Windows.Automation.ControlType]::Button)
        if ($ok -and $versionButton) { return $ok }
    }
    if ($Expected -eq 'help' -and -not $dialog -and $about) { return $about }
    if ($Expected -eq 'main' -and -not $dialog -and -not $about -and $help) { return $help }
    throw "Expected navigation state not observed: $Expected"
}

function Invoke-Step([string]$From, [string]$To, [string]$ControlName, $ControlType, $EdgeId) {
    $beforeCalls = $script:ExecutorCalls
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $null = Get-State $From
    $control = Find-Control $ControlName $ControlType
    if (-not $control) { throw "Required control not found: $ControlName" }
    $liveTarget = Get-Process -Id $TargetPid -ErrorAction Stop
    if ($liveTarget.MainWindowHandle -ne $targetHandle -or $liveTarget.MainModule.FileVersionInfo.ProductVersion -cne $version) { throw 'Target identity/version changed.' }
    Enable-AgentCursor
    try {
        $pattern = $control.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
        if (Test-AgentMeaningfulInputSince -Stamp $script:LastStamp -Point $script:LastPoint) { throw 'User input detected; navigation stopped.' }
        if (Get-AgentInputInUse) { throw 'A button or modifier is held; navigation stopped.' }
        if ([AgentProcessNative]::WindowProcessId((Get-AgentForegroundHandle)) -ne $TargetPid) { throw 'Target no longer owns the foreground.' }
        $script:ExecutorCalls++
        $pattern.Invoke()
        $script:LastStamp = Get-AgentInputStamp
        $script:LastPoint = Get-AgentPointerPosition
        $script:HeldHandle = Get-AgentForegroundHandle
        Set-AgentOwnInputStamp
    }
    finally { Restore-AgentCursor }
    if ($To -eq 'about') { $script:OpenedDialog = Find-Control $AboutWindowName ([System.Windows.Automation.ControlType]::Window) }
    $null = Get-State $To
    if ($From -eq 'about') { $script:OpenedDialog = $null }
    $clock.Stop()
    if ($Mode -eq 'Learn') {
        $signature = @{ state = $To; anchor = $(if ($To -eq 'main') { 'Help' } elseif ($To -eq 'help') { 'About Microsoft Visual Studio' } else { 'OK' }) }
        if ($To -eq 'about') { $signature.window = $AboutWindowName; $signature.versionButton = 'Copy version' }
        $null = Invoke-MapCli @('node', '--app-id', $AppId, '--node-id', $To, '--label', $To, '--signature', (ConvertTo-Json -InputObject $signature -Compress))
        $action = @{ name = $ControlName; controlType = $ControlType.ProgrammaticName; operation = 'invoke' }
        $edge = Invoke-MapCli @('edge', '--app-id', $AppId, '--source', $From, '--target', $To, '--action-type', 'uia', '--action', (ConvertTo-Json -InputObject $action -Compress), '--when', $contextJson)
        $EdgeId = $edge.edge_id
    }
    $calls = $script:ExecutorCalls - $beforeCalls
    $null = Invoke-MapCli @('result', '--edge-id', [string]$EdgeId, '--outcome', 'success', '--elapsed-ms', [string]$clock.ElapsedMilliseconds, '--tool-calls', [string]$calls)
    $script:Steps += [pscustomobject]@{ from = $From; to = $To; edgeId = $EdgeId; verified = $true; elapsedMs = $clock.ElapsedMilliseconds; executorCalls = $calls }
}

$lock = $null
$focus = $null
$sessionStarted = $false
try {
    $null = Get-State 'main'
    if ($Mode -eq 'Learn') {
        $null = Invoke-MapCli @('app', '--app-id', $AppId, '--name', 'Visual Studio Insiders Help/About', '--executable', 'devenv.exe', '--version', $version)
        $null = Invoke-MapCli @('node', '--app-id', $AppId, '--node-id', 'main', '--label', 'main', '--signature', '{"state":"main","anchor":"Help"}')
    }
    else {
        if (-not (Test-Path -LiteralPath $DatabasePath -PathType Leaf)) { throw 'No saved map exists; Reuse does not learn a replacement.' }
        $outbound = Invoke-MapCli @('plan', '--app-id', $AppId, '--from', 'main', '--to', 'about', '--context', $contextJson)
        $return = Invoke-MapCli @('plan', '--app-id', $AppId, '--from', 'about', '--to', 'main', '--context', $contextJson)
        $route = @($outbound.route) + @($return.route)
        if ($route.Count -ne 3 -or @($route | Where-Object { -not $_.verified }).Count -gt 0) { throw 'Saved map did not supply the three verified steps.' }
        $expected = @(
            @('main', 'help', 'Help', 'ControlType.MenuItem'),
            @('help', 'about', 'About Microsoft Visual Studio', 'ControlType.MenuItem'),
            @('about', 'main', 'OK', 'ControlType.Button')
        )
        for ($index = 0; $index -lt 3; $index++) {
            $step = $route[$index]
            if ($step.from -cne $expected[$index][0] -or $step.to -cne $expected[$index][1] -or $step.action.name -cne $expected[$index][2] -or $step.action.controlType -cne $expected[$index][3]) { throw 'Saved route is outside the approved Help/About smoke test.' }
        }
    }
    $lock = Enter-AgentUiLock -TimeoutMilliseconds 1000
    if (-not $lock) { throw 'Another agent owns the UI input lock.' }
    if (Get-AgentCursorSessionKind) { throw 'Another cursor session is active.' }
    $quiet = Wait-AgentUserQuiet -MaxWaitMilliseconds 10000
    if (-not $quiet.Quiet) { throw "UI navigation refused: $($quiet.Reason)" }
    $script:LastStamp = Get-AgentInputStamp
    $script:LastPoint = Get-AgentPointerPosition
    $focus = Save-AgentUserFocus
    $owner = Start-AgentCursorSession -Kind UiAutomation
    if ($owner -ne 'UiAutomation') { throw 'Another cursor session is active.' }
    $sessionStarted = $true
    Enable-AgentCursor
    try {
        if (Test-AgentMeaningfulInputSince -Stamp $script:LastStamp -Point $script:LastPoint) { throw 'User input detected before activation.' }
        if (Get-AgentInputInUse) { throw 'A button or modifier is held before activation.' }
        if (-not (Set-AgentForegroundWindow -Handle $targetHandle)) { throw 'Target activation failed.' }
        $script:LastStamp = Get-AgentInputStamp
        $script:LastPoint = Get-AgentPointerPosition
        Set-AgentOwnInputStamp
    }
    finally { Restore-AgentCursor }
    if ($Mode -eq 'Learn') {
        Invoke-Step 'main' 'help' 'Help' ([System.Windows.Automation.ControlType]::MenuItem) $null
        Invoke-Step 'help' 'about' 'About Microsoft Visual Studio' ([System.Windows.Automation.ControlType]::MenuItem) $null
        Invoke-Step 'about' 'main' 'OK' ([System.Windows.Automation.ControlType]::Button) $null
    }
    else {
        foreach ($step in $route) {
            if ($step.action_type -ne 'uia' -or $step.action.operation -ne 'invoke') { throw 'Unexpected saved action.' }
            $type = switch ($step.action.controlType) {
                'ControlType.MenuItem' { [System.Windows.Automation.ControlType]::MenuItem }
                'ControlType.Button' { [System.Windows.Automation.ControlType]::Button }
                default { throw 'Unsupported saved control type.' }
            }
            Invoke-Step $step.from $step.to $step.action.name $type $step.edge_id
        }
    }
}
finally {
    try {
        if ($script:OpenedDialog -and -not (Test-AgentMeaningfulInputSince -Stamp $script:LastStamp -Point $script:LastPoint) -and -not (Get-AgentInputInUse)) {
            Enable-AgentCursor
            try {
                $script:OpenedDialog.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
                $script:LastStamp = Get-AgentInputStamp
                $script:LastPoint = Get-AgentPointerPosition
                Set-AgentOwnInputStamp
            }
            finally { Restore-AgentCursor }
        }
    }
    finally {
        try {
            if ($focus) {
                $handback = Restore-AgentUserFocus -Context $focus -OwnStamp $script:LastStamp -OwnPoint $script:LastPoint -HeldHandle $script:HeldHandle
                if (-not $handback.Restored) { Write-Warning "Focus handback: $($handback.Reason)" }
            }
        }
        finally {
            if ($sessionStarted) { [void](Stop-AgentCursorSession -Kind UiAutomation) }
            Exit-AgentUiLock -Lock $lock
            $env:COPILOT_UI_MAP_DB = $previousDatabase
        }
    }
}
if (@($script:Steps).Count -ne 3 -or -not $handback.Restored) { throw 'Navigation or focus verification incomplete.' }
[pscustomobject]@{ mode = $Mode; database = $DatabasePath; appId = $AppId; steps = $script:Steps; reusedSavedRoute = ($Mode -eq 'Reuse'); focusRestored = $handback.Restored } | ConvertTo-Json -Depth 6
