# One fresh read-only public UIA probe. Python bounds its lifetime in an owned kill-on-close job.
# Folder selects existing live scope/configuration; no baseline, history, UI input or account reads.
param([Parameter(Mandatory = $true)][string]$Folder, [switch]$Loop)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Select-UiaMeterPanelIndex {
    param([object[]]$Rows)
    $selected = -1
    for ($i = 0; $i -lt $Rows.Count; $i++) {
        if ($Rows[$i].Type -ne 'Custom' -or $Rows[$i].AutomationId -cne 'CopilotUsageMeterPanel' -or $Rows[$i].IsOffscreen -ne $false) { continue }
        if ($selected -ne -1) { return -1 }
        $selected = $i
    }
    return $selected
}
function Select-UiaResponseUsage {
    param([object[]]$Rows)
    $unknown = @{ state = 'unavailable'; credits = $null; responseId = $null; detail = 'No unambiguous visible current response value.' }
    $numbers = @($Rows | Where-Object { $_.Type -eq 'Text' -and $_.IsOffscreen -eq $false -and $_.Name -cmatch '^[0-9]+(?:\.[0-9]+)?$' })
    if ($numbers.Count -ne 1) { return $unknown }
    $responses = @()
    foreach ($row in $Rows) {
        if ($row.Type -ne 'Button') { continue }
        $match = [regex]::Match($row.Name, '^Response (?<id>[1-9][0-9]*)(?: \(in progress\))?: (?<credits>[0-9]+(?:\.[0-9]+)?) credits(?: · .* estd\.)?$')
        if (-not $match.Success) { if ($row.Name -cmatch '^Response [0-9]+') { return $unknown }; continue }
        $id = 0
        $amount = [decimal]0
        if (-not [int]::TryParse($match.Groups['id'].Value, [ref]$id) -or
            -not [decimal]::TryParse($match.Groups['credits'].Value, [Globalization.NumberStyles]::AllowDecimalPoint, [Globalization.CultureInfo]::InvariantCulture, [ref]$amount)) { return $unknown }
        $responses += @{ id = $id; amount = $amount; hidden = $row.IsOffscreen }
    }
    if ($responses.Count -eq 0) { return $unknown }
    $latestId = ($responses | ForEach-Object { $_.id } | Measure-Object -Maximum).Maximum
    $latest = @($responses | Where-Object { $_.id -eq $latestId })
    $value = [decimal]0
    if ($latest.Count -ne 1 -or $latest[0].hidden -ne $false -or
        -not [decimal]::TryParse($numbers[0].Name, [Globalization.NumberStyles]::AllowDecimalPoint, [Globalization.CultureInfo]::InvariantCulture, [ref]$value) -or
        $value -ge [decimal]1000000000000000 -or $value -ne $latest[0].amount) { return $unknown }
    return @{ state = 'available'; credits = $value; responseId = [int]$latestId; detail = 'Current response of the displayed chat in pinned Visual Studio.' }
}

function Read-ResponseConfig {
    if ([IO.File]::Exists([IO.Path]::Combine($Folder, 'closed.flag')) -or [IO.File]::Exists([IO.Path]::Combine($Folder, 'stop.flag'))) { return $null }
    $path = [IO.Path]::Combine($Folder, 'usage-config.json')
    if (-not [IO.File]::Exists($path)) { return $null }
    if ((New-Object IO.FileInfo($path)).Length -gt 4096) { throw 'Invalid configuration.' }
    $config = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    $scope = [guid]::Empty
    $chatId = [guid]::Empty
    if ($config.schema -isnot [int] -or $config.schema -ne 1 -or
        $config.scopeId -isnot [string] -or $config.chat -isnot [string] -or
        -not [guid]::TryParseExact($config.scopeId, 'D', [ref]$scope) -or
        -not [guid]::TryParseExact($config.chat, 'D', [ref]$chatId) -or
        ([IO.DirectoryInfo]([IO.Path]::GetFullPath($Folder).TrimEnd('\'))).Name -ine $config.chat -or
        $config.vsProcessId -isnot [int] -or $config.vsProcessId -lt 1 -or
        $config.windowsSessionId -isnot [int] -or $config.windowsSessionId -lt 0 -or
        $config.vsCreatedFileTime -isnot [string] -or $config.vsCreatedFileTime -cnotmatch '^[0-9]+$') { throw 'Invalid configuration.' }
    return $config
}

function Test-ResponseOwner {
    param($Config)
    try { $owner = [Diagnostics.Process]::GetProcessById($Config.vsProcessId) } catch [ArgumentException] { return $false }
    $self = [Diagnostics.Process]::GetCurrentProcess()
    return ($null -ne $owner -and -not $owner.HasExited -and $owner.ProcessName -ieq 'devenv' -and
        $owner.SessionId -eq $Config.windowsSessionId -and $self.SessionId -eq $Config.windowsSessionId -and
        $owner.StartTime.ToUniversalTime().ToFileTimeUtc().ToString([Globalization.CultureInfo]::InvariantCulture) -ceq $Config.vsCreatedFileTime)
}

$script:panelCache = $null
$script:probeCount = 0
function Invoke-ResponseProbe {
$result = [ordered]@{ schema = 1; source = 'meter-uia-response'; scopeId = $null; chat = $null;
    vsProcessId = $null; vsCreatedFileTime = $null; windowsSessionId = $null;
    state = 'unavailable'; credits = $null; responseId = $null; updatedUtc = $null; detail = 'Live scope is closed or not configured.' }
$phase = 'config'
$script:probeCount++
# Re-run the full unique-panel search periodically so a second panel is never missed.
if ($script:probeCount % 40 -eq 0) { $script:panelCache = $null }
try {
    $config = Read-ResponseConfig
    if ($null -ne $config) {
        $phase = 'uia'
        foreach ($key in @('scopeId', 'chat', 'vsProcessId', 'vsCreatedFileTime', 'windowsSessionId')) { $result[$key] = $config.$key }
        if (-not (Test-ResponseOwner $config)) {
            $result.detail = 'Pinned Visual Studio owner is unavailable.'
        } else {
            Add-Type -AssemblyName UIAutomationClient
            Add-Type -AssemblyName UIAutomationTypes
            $owner = [Diagnostics.Process]::GetProcessById($config.vsProcessId)
            $hwnd = $owner.MainWindowHandle
            if ($hwnd -eq [IntPtr]::Zero) {
                $result.detail = 'Pinned Visual Studio window is unavailable.'
            } else {
                $root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
                if ($root.Current.ProcessId -ne $config.vsProcessId -or $root.Current.IsOffscreen) {
                    $result.detail = 'Pinned Visual Studio window is unavailable.'
                } else {
                    $panelCondition = New-Object System.Windows.Automation.AndCondition(
                        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, 'CopilotUsageMeterPanel')),
                        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Custom)))
                    $panel = $null
                    if ($null -ne $script:panelCache) {
                        try {
                            if ($script:panelCache.Current.ProcessId -eq $config.vsProcessId -and -not $script:panelCache.Current.IsOffscreen -and
                                $script:panelCache.Current.AutomationId -ceq 'CopilotUsageMeterPanel') { $panel = $script:panelCache }
                        } catch { $panel = $null }
                    }
                    if ($null -eq $panel) {
                        $script:panelCache = $null
                        $panels = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $panelCondition)
                        $panelRows = @($panels | ForEach-Object { @{ Type = $_.Current.ControlType.ProgrammaticName.Replace('ControlType.', ''); AutomationId = $_.Current.AutomationId; IsOffscreen = $_.Current.IsOffscreen } })
                        $panelIndex = Select-UiaMeterPanelIndex $panelRows
                        if ($panelIndex -ge 0) { $panel = $panels[$panelIndex]; $script:panelCache = $panel }
                    }
                    if ($null -eq $panel) {
                        $result.detail = 'No unique visible Usage Meter panel.'
                    } else {
                        $cache = New-Object System.Windows.Automation.CacheRequest
                        $cache.TreeScope = [System.Windows.Automation.TreeScope]::Element
                        $cache.Add([System.Windows.Automation.AutomationElement]::NameProperty)
                        $cache.Add([System.Windows.Automation.AutomationElement]::ControlTypeProperty)
                        $cache.Add([System.Windows.Automation.AutomationElement]::IsOffscreenProperty)
                        $condition = New-Object System.Windows.Automation.OrCondition(
                            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)),
                            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)))
                        $activation = $cache.Activate()
                        try {
                            $controls = $panel.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
                            $rows = @($controls | ForEach-Object { @{ Name = $_.Cached.Name; Type = $_.Cached.ControlType.ProgrammaticName.Replace('ControlType.', ''); IsOffscreen = $_.Cached.IsOffscreen } })
                        } finally { $activation.Dispose() }
                        $selected = Select-UiaResponseUsage $rows
                        foreach ($key in @('state', 'credits', 'responseId', 'detail')) { $result[$key] = $selected[$key] }
                        if ($panel.Current.IsOffscreen -or $root.Current.IsOffscreen) {
                            $result.state = 'unavailable'; $result.credits = $null; $result.responseId = $null; $result.detail = 'Usage Meter became hidden.'
                        }
                    }
                }
            }
        }
        $phase = 'config'
        $current = Read-ResponseConfig
        $phase = 'uia'
        $same = $null -ne $current
        foreach ($key in @('scopeId', 'chat', 'vsProcessId', 'vsCreatedFileTime', 'windowsSessionId')) {
            if ($null -eq $current -or $current.$key -cne $config.$key) { $same = $false }
        }
        if (-not $same -or -not (Test-ResponseOwner $config)) {
            $result.state = 'unavailable'; $result.credits = $null; $result.responseId = $null; $result.detail = 'Live scope or Visual Studio owner changed.'
        }
    }
} catch {
    $script:panelCache = $null
    $result.state = 'error'; $result.credits = $null; $result.responseId = $null; $result.detail = 'UIA response probe failed (uia-failure).'
    $failure = $_.Exception
    while ($null -ne $failure) {
        if ($failure.GetType().FullName -eq 'System.Windows.Automation.ElementNotAvailableException') {
            $result.state = 'unavailable'; $result.detail = 'Usage Meter controls are unavailable.'; break
        }
        if ($failure -is [ComponentModel.Win32Exception]) {
            $result.detail = 'UIA response probe failed (win32=' + $failure.NativeErrorCode.ToString([Globalization.CultureInfo]::InvariantCulture) + ').'
        } elseif ($failure -is [UnauthorizedAccessException]) {
            $result.detail = 'UIA response probe failed (access-denied).'
        } elseif ($null -eq $failure.InnerException) {
            $result.detail = 'UIA response probe failed (hresult=' + $failure.HResult.ToString([Globalization.CultureInfo]::InvariantCulture) + ').'
        }
        $failure = $failure.InnerException
    }
    if ($result.state -eq 'error' -and $phase -eq 'config') { $result.detail = 'UIA response probe failed (config-invalid).' }
}
$result.updatedUtc = [DateTime]::UtcNow.ToString('o')
return $result
}

if ($Loop) {
    # One compact JSON line per 'go'; any other line or end of input stops the helper.
    while ([Console]::ReadLine() -eq 'go') {
        $probe = @(Invoke-ResponseProbe)[-1]
        [Console]::Out.WriteLine(($probe | ConvertTo-Json -Compress))
        [Console]::Out.Flush()
    }
} else {
    @(Invoke-ResponseProbe)[-1] | ConvertTo-Json -Compress
}
