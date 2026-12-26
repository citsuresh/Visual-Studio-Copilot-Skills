# Offline speech-diagnostic and cleanup regressions; no audio or live-session processes are started.
# Scripts selects source/draft; only an owned temporary fixture is created and removed.
[CmdletBinding()]
param([string]$Scripts)
$ErrorActionPreference = 'Stop'
if (-not $Scripts) { $Scripts = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'live-chat\scripts' }
$tokens = $null
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $Scripts 'Speak-InPill.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
foreach ($name in 'ConvertTo-SpeechDiagnostic','Read-SpeechCapture','Get-SafeChildOutput','Write-SpeechFailure') {
    $definition = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
    if (-not $definition) { throw "Missing diagnostic function: $name" }
    . ([scriptblock]::Create($definition.Extent.Text))
}
$outerTry = @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.TryStatementAst] })
if ($outerTry.Count -ne 1) { throw 'Expected one outer speech lifecycle try/finally.' }
$cleanupText = $outerTry[0].Finally.Extent.Text
$cleanup = [scriptblock]::Create($cleanupText.Substring(1, $cleanupText.Length - 2))
$Folder = Join-Path ([IO.Path]::GetTempPath()) ('speech-diagnostic-test-' + [guid]::NewGuid().ToString('N'))
$count = 0
function Check([bool]$Condition, [string]$Name) {
    if (-not $Condition) { throw "FAIL: $Name" }
    $script:count++
}
function New-TestLock {
    $value = [pscustomobject]@{ Released = $false; Disposed = $false }
    $value | Add-Member ScriptMethod ReleaseMutex { $this.Released = $true }
    $value | Add-Member ScriptMethod Dispose { $this.Disposed = $true }
    return $value
}
try {
    New-Item -ItemType Directory -Path $Folder | Out-Null
    $attemptId = 'synthetic'
    $stdoutFile = Join-Path $Folder 'stdout.tmp'
    $stderrFile = Join-Path $Folder 'stderr.tmp'
    $childErrorFile = Join-Path $Folder 'child.tmp'
    $Text = 'PRIVATE_SYNTHETIC_REPLY_' + ('x' * 5000)
    $quoted = $Text.Replace("'", "''")
    [IO.File]::WriteAllText($childErrorFile, $Text)
    Write-SpeechFailure -Phase 'child-exit' -Message 'Fixture failure' -ExceptionType 'FixtureException' -ProcessId 123 -ExitCode 5
    $log = Join-Path $Folder 'speech-error.log'
    $record = Get-Content -LiteralPath $log -Raw | ConvertFrom-Json
    Check (-not $record.childError.Contains('PRIVATE_SYNTHETIC_REPLY_') -and $record.childError.Contains('omitted')) 'oversized captures omit reply prefixes rather than truncate before redaction'
    Check ($record.phase -eq 'child-exit' -and $record.exitCode -eq 5 -and $record.exceptionType -eq 'FixtureException') 'safe failure metadata remains available'
    $Text = "Short synthetic reply with 'quotes'"
    $quoted = $Text.Replace("'", "''")
    [IO.File]::WriteAllText($childErrorFile, 'Error: ' + $quoted)
    Write-SpeechFailure -Phase 'child-exit' -Message ('Failed: ' + $Text) -ExceptionType '' -ProcessId 123 -ExitCode 5
    $record = @(Get-Content -LiteralPath $log | ForEach-Object { $_ | ConvertFrom-Json })[-1]
    Check ($record.childError.Contains('[reply text redacted]') -and -not $record.childError.Contains('Short synthetic')) 'bounded quoted captures are redacted'
    Check ($record.message.Contains('[reply text redacted]')) 'exception messages redact the full reply before limiting output'

    $locked = $true
    $lock = New-TestLock
    $speaker = [pscustomobject]@{ HasExited = $false; Killed = $false; Disposed = $false; Timeout = 0 }
    $speaker | Add-Member ScriptMethod Kill { $this.Killed = $true }
    $speaker | Add-Member ScriptMethod WaitForExit { param($Timeout) $this.Timeout = $Timeout; return $false }
    $speaker | Add-Member ScriptMethod Dispose { $this.Disposed = $true }
    $ownership = Join-Path $Folder 'speaker-process.json'
    [IO.File]::WriteAllText($ownership, 'preserve fixture ownership')
    $failure = ''
    try { . $cleanup } catch { $failure = $_.Exception.Message }
    Check ($speaker.Killed -and $speaker.Timeout -eq 5000 -and $failure.Contains('five seconds')) 'termination uses a bounded wait and reports failure'
    Check ($speaker.Disposed -and $lock.Released -and $lock.Disposed) 'termination failure still disposes the process and releases the speech mutex'
    Check (Test-Path -LiteralPath $ownership) 'failed termination preserves ownership for recovery'

    $speaker = $null
    $lock = New-TestLock
    function Remove-Item { param([string]$LiteralPath) throw 'Synthetic capture cleanup failure' }
    $failure = ''
    try { . $cleanup } catch { $failure = $_.Exception.Message }
    finally { Microsoft.PowerShell.Management\Remove-Item -LiteralPath 'Function:\Remove-Item' }
} finally {
    Microsoft.PowerShell.Management\Remove-Item -LiteralPath $Folder -Recurse -Force
}
Check ($failure.Contains('Synthetic capture cleanup failure') -and $lock.Released -and $lock.Disposed) 'capture cleanup failure remains explicit and cannot strand the speech mutex'
Add-Type -TypeDefinition 'using System.Collections.Generic; public static class ProcessMute { public static List<bool> Mutes = new List<bool>(); public static int SetMute(int id, bool mute) { Mutes.Add(mute); return 1; } public static int SetVolume(int id, float level) { return 1; } }'
$loop = $ast.Find({ param($node) $node -is [Management.Automation.Language.WhileStatementAst] -and $node.Condition.Extent.Text -like '*speaker.HasExited*' }, $true)
if (-not $loop) { throw 'Missing speech monitoring loop.' }
$Folder = Join-Path ([IO.Path]::GetTempPath()) ('speech-mute-test-' + [guid]::NewGuid().ToString('N'))
$speaker = [pscustomobject]@{ Id = 1; Polls = 0 }
$speaker | Add-Member ScriptProperty HasExited { $this.Polls++; $this.Polls -gt 1 }
function Read-Volume { 100 }
function Read-Live { '' }
$speechStart = Get-Date
$appliedVolume = -1
$lastApply = [DateTime]::MinValue
$wasMuted = $false
$baseline = ''
. ([scriptblock]::Create($loop.Extent.Text))
Check ([ProcessMute]::Mutes.Count -eq 1 -and -not [ProcessMute]::Mutes[0]) 'an unmuted reply clears a mute that Windows remembered from an earlier reply'
Write-Output "PASS: $count speech diagnostic/cleanup assertions (no audio or live processes)."
