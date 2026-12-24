# Read-only UIA observation of a pinned VS cost control; writes numeric samples only to a new OutputFile.
# Parameters select process identity, window, provider/control pattern, duration, cadence and optional reply-handoff marker.
# Does not click, activate, install, speak or terminate processes. UIA calls can exceed the observation duration.
# Mode Events compares numeric Name/TextChanged events against independent samples; it changes no skill runtime.
param(
    [Parameter(Mandatory = $true)][ValidateRange(1, 2147483647)][int]$HostProcessId,
    [Parameter(Mandatory = $true)][long]$ExpectedCreationFileTime,
    [Parameter(Mandatory = $true)][int]$WindowsSessionId,
    [Parameter(Mandatory = $true)][long]$WindowHandle,
    [Parameter(Mandatory = $true)][string]$OutputFile,
    [string]$PanelAutomationId = 'CopilotUsageMeterPanel',
    [string]$LabelPattern = '^Session cost\s+(?<credits>[0-9]+(?:\.[0-9]+)?)$',
    [ValidateRange(1, 600)][int]$Seconds = 90,
    [ValidateRange(100, 10000)][int]$PollMilliseconds = 500,
    [string]$HandoffFile = '',
    [ValidateSet('Poll', 'Events')][string]$Mode = 'Poll'
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
function Initialize-UiaUsageEvents {
    Add-Type -ReferencedAssemblies UIAutomationClient, UIAutomationTypes, System -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Globalization;
using System.Text.RegularExpressions;
using System.Windows.Automation;
public sealed class UiaUsageEvents : IDisposable {
    public readonly ConcurrentQueue<string> Events = new ConcurrentQueue<string>();
    private AutomationElement panel, text;
    private bool names, structures, texts;
    public void HandleName(object sender, AutomationPropertyChangedEventArgs args) {
        string value = args.NewValue as string;
        decimal amount;
        if (args.Property == AutomationElement.NameProperty && value != null &&
            Regex.IsMatch(value, @"\A[0-9]+(?:\.[0-9]+)?\z") &&
            decimal.TryParse(value, NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out amount))
            Events.Enqueue("name:" + amount.ToString(CultureInfo.InvariantCulture));
    }
    public void HandleText(object sender, AutomationEventArgs args) { Events.Enqueue("text"); }
    public void HandleStructure(object sender, StructureChangedEventArgs args) { Events.Enqueue("structure"); }
    public bool Attach(AutomationElement selectedPanel, AutomationElement selectedText) {
        panel = selectedPanel; text = selectedText;
        Automation.AddAutomationPropertyChangedEventHandler(panel, TreeScope.Subtree,
            HandleName, AutomationElement.NameProperty);
        names = true;
        Automation.AddStructureChangedEventHandler(panel, TreeScope.Subtree, HandleStructure);
        structures = true;
        object pattern;
        bool supported = text.TryGetCurrentPattern(TextPattern.Pattern, out pattern);
        if (supported) {
            Automation.AddAutomationEventHandler(TextPattern.TextChangedEvent, text, TreeScope.Element, HandleText);
            texts = true;
        }
        return supported;
    }
    public void Dispose() {
        try {
            if (texts) Automation.RemoveAutomationEventHandler(TextPattern.TextChangedEvent, text, HandleText);
        } finally {
            try {
                if (structures) Automation.RemoveStructureChangedEventHandler(panel, HandleStructure);
            } finally {
                if (names) Automation.RemoveAutomationPropertyChangedEventHandler(panel, HandleName);
            }
        }
    }
}
'@
}
$pattern = New-Object Text.RegularExpressions.Regex($LabelPattern)
if ($pattern.GetGroupNames() -notcontains 'credits') { throw 'LabelPattern must contain a named credits capture.' }
function Assert-HostIdentity {
    $hostProcess = Get-Process -Id $HostProcessId -ErrorAction Stop
    if ($hostProcess.ProcessName -ine 'devenv' -or $hostProcess.SessionId -ne $WindowsSessionId -or
        $hostProcess.StartTime.ToUniversalTime().ToFileTimeUtc() -ne $ExpectedCreationFileTime) {
        throw 'Pinned Visual Studio process identity changed; observation stopped.'
    }
}
Assert-HostIdentity
$root = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$WindowHandle)
if ($root.Current.ProcessId -ne $HostProcessId) { throw 'Window does not belong to the pinned Visual Studio process.' }
$panelCondition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $PanelAutomationId)
$panel = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $panelCondition)
if (-not $panel) { throw 'Selected cost provider panel is not exposed through UIA.' }
if ($Mode -eq 'Events') {
    $visible = @($root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $panelCondition) |
        Where-Object { -not $_.Current.IsOffscreen -and $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Custom })
    if ($visible.Count -ne 1) { throw 'Event probe requires exactly one visible Custom Usage Meter panel.' }
    $panel = $visible[0]
}
$cache = New-Object System.Windows.Automation.CacheRequest
$cache.TreeScope = [System.Windows.Automation.TreeScope]::Element
$cache.Add([System.Windows.Automation.AutomationElement]::NameProperty)
$cache.Add([System.Windows.Automation.AutomationElement]::IsOffscreenProperty)
$textCondition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
function Read-Credits {
    Assert-HostIdentity
    $activation = $cache.Activate()
    try {
        $texts = $panel.FindAll([System.Windows.Automation.TreeScope]::Descendants, $textCondition)
        $values = @()
        foreach ($text in $texts) {
            $match = $pattern.Match($text.Cached.Name)
            if ($match.Success -and -not $text.Cached.IsOffscreen) {
                $values += [decimal]::Parse($match.Groups['credits'].Value, [Globalization.CultureInfo]::InvariantCulture)
            }
        }
        if ($values.Count -ne 1) { throw 'Expected one visible cost label; no unambiguous current value is available.' }
        return $values[0]
    } finally { $activation.Dispose() }
}
$stream = [IO.File]::Open([IO.Path]::GetFullPath($OutputFile), [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
$writer = New-Object IO.StreamWriter($stream, (New-Object Text.UTF8Encoding($false)))
$writer.AutoFlush = $true
$completed = $false
$previous = $null
$clock = [Diagnostics.Stopwatch]::StartNew()
$collector = $null
$nameEvents = $textEvents = $structureEvents = $numericChanges = 0
try {
    if ($Mode -eq 'Events') {
        Initialize-UiaUsageEvents
        $targets = @($panel.FindAll([System.Windows.Automation.TreeScope]::Descendants, $textCondition) |
            Where-Object { -not $_.Current.IsOffscreen -and $pattern.IsMatch($_.Current.Name) })
        if ($targets.Count -ne 1) { throw 'Event probe requires exactly one visible matching numeric text control.' }
        $collector = New-Object UiaUsageEvents
        $supported = $collector.Attach($panel, $targets[0])
        $writer.WriteLine((@{ event = 'subscribed'; textPattern = $supported; utc = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json -Compress))
        Write-Output "EVENT PROBE SUBSCRIBED textPattern=$supported"
    }
    do {
        $credits = Read-Credits
        if ($null -ne $previous -and $credits -ne $previous) { $numericChanges++ }
        if ($null -ne $collector) {
            $entry = ''
            while ($collector.Events.TryDequeue([ref]$entry)) {
                $notification = @{ event = $entry; utc = [DateTime]::UtcNow.ToString('o') }
                if ($entry.StartsWith('name:')) {
                    $nameEvents++
                    $notification.event = 'name-changed'
                    $notification.credits = [decimal]::Parse($entry.Substring(5), [Globalization.CultureInfo]::InvariantCulture)
                } elseif ($entry -eq 'text') { $textEvents++ } else { $structureEvents++ }
                $writer.WriteLine(($notification | ConvertTo-Json -Compress))
            }
        }
        $sample = [ordered]@{ event = 'sample'; utc = [DateTime]::UtcNow.ToString('o'); credits = $credits;
            changed = ($null -ne $previous -and $credits -ne $previous);
            afterHandoff = ($HandoffFile -ne '' -and (Test-Path -LiteralPath $HandoffFile)) }
        $writer.WriteLine(($sample | ConvertTo-Json -Compress))
        if ($null -eq $previous) { Write-Output "MONITOR READY credits=$credits observerPid=$PID file=$OutputFile" }
        $previous = $credits
        Start-Sleep -Milliseconds $PollMilliseconds
    } while ($clock.Elapsed.TotalSeconds -lt $Seconds)
    $completed = $true
} finally {
    try {
        if ($null -ne $collector) { $collector.Dispose() }
    } catch {
        $completed = $false
        throw
    } finally {
        try {
            $writer.WriteLine((@{ event = 'ended'; utc = [DateTime]::UtcNow.ToString('o'); state = $(if ($completed) { 'completed' } else { 'error' });
                numericChanges = $numericChanges; nameEvents = $nameEvents; textEvents = $textEvents; structureEvents = $structureEvents } | ConvertTo-Json -Compress))
        } finally { $writer.Dispose() }
    }
}
