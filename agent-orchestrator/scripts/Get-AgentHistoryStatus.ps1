<#
.SYNOPSIS
Short, fixed-size status of a Copilot Chat agent read from its chat history (events.jsonl). Read-only.
.DESCRIPTION
The middle fallback between the mailbox and the UI: use it when a report is overdue, or to check a final result.
It never types, clicks or changes a file, and never prints the raw log. The log format is internal to Visual Studio
and can change; treat State 'Unknown' or an error as "read the chat instead".

State (main agent, since its last prompt):
  Finished          a usage checkpoint was written and no agent work follows it
  Aborted           the person or a steer stopped the turn
  WaitingPermission a permission request has no answer yet (not yet seen live; confirm with the UI)
  WaitingQuestion   an ask_user / ask_question tool is still open
  Working           no end marker, and a tool is still open (see OpenTools and LogAgeSeconds) or the log changed
                    within -QuietSeconds
  Quiet             no end marker and the log is older than that: finished without a checkpoint, thinking or stuck.
					This is NOT proof of completion.
.PARAMETER SessionId
Chat id or its unique start.
.PARAMETER Contains
Text that one of the chat's prompts contains, for example '-Channel w1410834'. The newest matching chat wins;
MatchedBy and OtherMatches say what else was considered.
.EXAMPLE
.\Get-AgentHistoryStatus.ps1 -Contains '-Channel w1410834'
#>
[CmdletBinding(DefaultParameterSetName = 'Id')]
param(
	[Parameter(Mandatory, ParameterSetName = 'Id')][string]$SessionId,
	[Parameter(Mandatory, ParameterSetName = 'Text')][string]$Contains,
	[ValidateRange(0, 8000)][int]$MaxReplyChars = 1500,
	[ValidateRange(1, 3600)][int]$QuietSeconds = 90,
	[string]$StoreRoot = (Join-Path $env:LOCALAPPDATA 'Microsoft\VisualStudio\CopilotCli')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Web.Extensions
$json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$json.MaxJsonLength = [int]::MaxValue

# Visual Studio keeps the log open for writing, so it must be opened with ReadWrite sharing.
function Read-LogLine([string]$Path) {
	$stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
	$reader = New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8)
	try { while ($null -ne ($line = $reader.ReadLine())) { $line } } finally { $reader.Dispose() }
}

function ConvertFrom-LogLine([string]$Line) {
	try { $json.DeserializeObject($Line) } catch { $null }
}

$sessions = Join-Path $StoreRoot 'session-state'
$logs = @(Get-ChildItem -LiteralPath $sessions -Directory -ErrorAction SilentlyContinue | ForEach-Object {
		$file = Join-Path $_.FullName 'events.jsonl'
		if (Test-Path -LiteralPath $file) { Get-Item -LiteralPath $file }
	} | Sort-Object LastWriteTimeUtc -Descending)

$others = 0
if ($PSCmdlet.ParameterSetName -eq 'Id') {
	$found = @($logs | Where-Object { $_.Directory.Name.StartsWith($SessionId, [StringComparison]::OrdinalIgnoreCase) })
	if ($found.Count -gt 1) { throw "SessionId '$SessionId' matches $($found.Count) chats; give more of the id." }
}
else {
	$needle = $json.Serialize($Contains).Trim('"')
	$found = @(foreach ($log in $logs) {
			foreach ($line in Read-LogLine $log.FullName) {
				if ($line.IndexOf('"user.message"', [StringComparison]::Ordinal) -lt 0 -or
					$line.IndexOf($needle, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
				$e = ConvertFrom-LogLine $line
				if ($e -and $e['type'] -eq 'user.message' -and -not $e['agentId'] -and
					([string]$e['data']['content']).IndexOf($Contains, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
					$log
					break
				}
			}
		})
	$others = [Math]::Max(0, $found.Count - 1)
}
if (-not $found.Count) { throw 'No chat matches. Check the id or text, or read the chat through the UI.' }
$log = $found[0]

$permissions = @{}
$openTools = [ordered]@{}
$state = @{ Prompt = $null; Reply = ''; ReplyAt = $null; LastAt = $null; LastTool = $null; Tools = 0; End = $null }

foreach ($line in Read-LogLine $log.FullName) {
	# Large tool results are skipped without parsing when their type is not needed.
	if ($line -notmatch '"type":"(user\.message|assistant\.|abort|session\.usage_checkpoint|permission\.|tool\.execution_)') { continue }
	$e = ConvertFrom-LogLine $line
	if (-not $e -or $e['agentId']) { continue }
	$data = $e['data']
	$type = [string]$e['type']
	switch -Regex ($type) {
		'^user\.message$' {
			$state.Prompt = $e['timestamp']; $state.Reply = ''; $state.ReplyAt = $null; $state.Tools = 0; $state.End = $null
			$permissions.Clear(); $openTools.Clear()
		}
		'^assistant\.turn_start$' { $state.End = $null }
		'^assistant\.message$' {
			if ($data['content']) { $state.Reply = [string]$data['content']; $state.ReplyAt = $e['timestamp'] }
		}
		'^abort$' { $state.End = 'Aborted' }
		'^session\.usage_checkpoint$' { if ($state.End -ne 'Aborted') { $state.End = 'Finished' } }
		'^permission\.requested$' { $permissions[[string]$data['requestId']] = $true }
		'^permission\.completed$' { $permissions.Remove([string]$data['requestId']) }
		'^tool\.execution_start$' {
			$state.End = $null; $state.Tools++; $state.LastTool = [string]$data['toolName']
			$openTools[[string]$data['toolCallId']] = [string]$data['toolName']
		}
		'^tool\.execution_complete$' { $openTools.Remove([string]$data['toolCallId']) }
	}
	$state.LastAt = $e['timestamp']
}

$age = [int]([DateTime]::UtcNow - $log.LastWriteTimeUtc).TotalSeconds
$status = if ($state.End) { $state.End }
elseif ($permissions.Count) { 'WaitingPermission' }
elseif (@($openTools.Values) -match '^ask_(user|question)$') { 'WaitingQuestion' }
elseif (-not $state.Prompt) { 'Unknown' }
elseif ($age -le $QuietSeconds -or $openTools.Count) { 'Working' }
else { 'Quiet' }

$reply = [string]$state.Reply
$truncated = $reply.Length -gt $MaxReplyChars
if ($truncated) { $reply = $reply.Substring($reply.Length - $MaxReplyChars) }

[pscustomobject]@{
	SessionId          = $log.Directory.Name
	State              = $status
	LogAgeSeconds      = $age
	LastPromptAt       = $state.Prompt
	LastEventAt        = $state.LastAt
	ToolCalls          = $state.Tools
	LastTool           = $state.LastTool
	OpenTools          = @($openTools.Values)
	PendingPermissions = $permissions.Count
	ReplyAt            = $state.ReplyAt
	ReplyTruncated     = $truncated
	Reply              = $reply
	OtherMatches       = $others
}
