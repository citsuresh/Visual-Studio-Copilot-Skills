# Repository-only pure selection/config/ownership tests. No live UIA, input or audio.
param([string]$Scripts = '')
$ErrorActionPreference = 'Stop'
if (-not $Scripts) {
    $Scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
    if (-not (Test-Path -LiteralPath (Join-Path $Scripts 'Read-UiaResponseUsage.ps1'))) {
        $Scripts = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'live-chat\scripts'
    }
}
$scriptPath = Join-Path $Scripts 'Read-UiaResponseUsage.ps1'
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
foreach ($name in @('Select-UiaMeterPanelIndex', 'Select-UiaResponseUsage', 'Read-ResponseConfig', 'Test-ResponseOwner')) {
    $function = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
    Invoke-Expression $function.Extent.Text
}
$count = 0
function Assert { param($Condition, [string]$Label) if (-not $Condition) { throw "FAIL: $Label" }; $script:count++ }
function TextRow { param($Name, $Hidden = $false) return @{ Type = 'Text'; Name = $Name; IsOffscreen = $Hidden } }
function ButtonRow { param($Id, $Amount, $Hidden = $false) return @{ Type = 'Button'; Name = "Response $Id (in progress): $Amount credits · `$$Amount estd."; IsOffscreen = $Hidden } }
$rows = @((TextRow '1.8'), (TextRow 'Session cost 761.7'), (TextRow 'Local 5450'), (ButtonRow 19 '4.2'), (ButtonRow 20 '1.8'))
$r = Select-UiaResponseUsage $rows
Assert ($r.state -eq 'available' -and $r.credits -eq [decimal]1.8 -and $r.responseId -eq 20) 'bare current value, not totals or old response'
$r = Select-UiaResponseUsage @((TextRow '0.2'), (ButtonRow 20 '1.8'), (ButtonRow 21 '0.2'))
Assert ($r.state -eq 'available' -and $r.responseId -eq 21 -and $r.credits -eq [decimal]0.2) 'new response identity and lower value'
$r = Select-UiaResponseUsage @((TextRow '0'), (ButtonRow 21 '0'))
Assert ($r.state -eq 'available' -and $r.credits -eq 0) 'explicit observed zero is valid'
$cases = @(
    @{ label = 'missing'; rows = @((ButtonRow 20 '1.8')) },
    @{ label = 'hidden text'; rows = @((TextRow '1.8' $true), (ButtonRow 20 '1.8')) },
    @{ label = 'ambiguous bare texts'; rows = @((TextRow '1.8'), (TextRow '1.8'), (ButtonRow 20 '1.8')) },
    @{ label = 'missing chart'; rows = @((TextRow '1.8')) },
    @{ label = 'hidden latest chart'; rows = @((TextRow '1.8'), (ButtonRow 19 '1.8'), (ButtonRow 20 '1.8' $true)) },
    @{ label = 'duplicate latest chart'; rows = @((TextRow '1.8'), (ButtonRow 20 '1.8'), (ButtonRow 20 '1.8')) },
    @{ label = 'latest mismatch'; rows = @((TextRow '1.8'), (ButtonRow 19 '1.8'), (ButtonRow 20 '2.1')) },
    @{ label = 'total only'; rows = @((TextRow 'Session cost 761.7'), (ButtonRow 20 '761.7')) },
    @{ label = 'non bare'; rows = @((TextRow '1.8 credits'), (ButtonRow 20 '1.8')) },
    @{ label = 'malformed latest'; rows = @((TextRow '1.8'), (ButtonRow 19 '1.8'), @{ Type = 'Button'; Name = 'Response 20: invalid'; IsOffscreen = $false }) },
    @{ label = 'oversize numeric'; rows = @((TextRow '1000000000000000'), (ButtonRow 20 '1000000000000000')) },
    @{ label = 'negative'; rows = @((TextRow '-1'), (ButtonRow 20 '-1')) }
)
foreach ($case in $cases) {
    $r = Select-UiaResponseUsage $case.rows
    Assert ($r.state -eq 'unavailable' -and $null -eq $r.credits -and $null -eq $r.responseId) $case.label
}
$r = Select-UiaResponseUsage @((TextRow '1.8'), (TextRow '5450' $true), (ButtonRow 20 '1.8'))
Assert ($r.state -eq 'available') 'hidden unrelated bare value ignored'
$panel = @{ Type = 'Custom'; AutomationId = 'CopilotUsageMeterPanel'; IsOffscreen = $false }
$hiddenPanel = @{ Type = 'Custom'; AutomationId = 'CopilotUsageMeterPanel'; IsOffscreen = $true }
Assert ((Select-UiaMeterPanelIndex @($panel)) -eq 0) 'unique visible panel selected'
Assert ((Select-UiaMeterPanelIndex @($hiddenPanel, $panel)) -eq 1) 'hidden panel ignored'
Assert ((Select-UiaMeterPanelIndex @()) -eq -1) 'missing panel rejected'
Assert ((Select-UiaMeterPanelIndex @($hiddenPanel)) -eq -1) 'hidden panel rejected'
Assert ((Select-UiaMeterPanelIndex @($panel, $panel)) -eq -1) 'ambiguous visible panels rejected'
Assert ((Select-UiaMeterPanelIndex @(@{ Type = 'Text'; AutomationId = 'CopilotUsageMeterPanel'; IsOffscreen = $false })) -eq -1) 'wrong control type rejected'
Assert ((Select-UiaMeterPanelIndex @(@{ Type = 'Custom'; AutomationId = 'Other'; IsOffscreen = $false })) -eq -1) 'wrong panel identity rejected'
$source = Get-Content -LiteralPath $scriptPath -Raw
Assert ($source.Contains('$panelIndex -ge 0') -and $source.Contains("::ControlTypeProperty, [System.Windows.Automation.ControlType]::Custom")) 'unique visible Custom panel gate'
Assert ($source.Contains('$controls = $panel.FindAll') -and -not $source.Contains('Session cost')) 'scoped descendant cache and no total pattern'
$root = Join-Path $PSScriptRoot ('.fixtures-' + [guid]::NewGuid().ToString('N'))
$Folder = Join-Path $root ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $Folder -Force | Out-Null
try {
    $config = @{ schema = 1; scopeId = [guid]::NewGuid().ToString(); chat = Split-Path -Leaf $Folder; vsProcessId = $PID; vsCreatedFileTime = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToFileTimeUtc().ToString(); windowsSessionId = (Get-Process -Id $PID).SessionId }
    $config | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Folder 'usage-config.json') -Encoding UTF8
    $read = Read-ResponseConfig
    Assert ($read.scopeId -eq $config.scopeId) 'config accepted without baseline'
    Assert (-not (Test-ResponseOwner $read)) 'running same-session non-devenv rejected'
    $out = & $scriptPath -Folder $Folder | ConvertFrom-Json
    Assert ($out.state -eq 'unavailable' -and $null -eq $out.credits -and $out.source -eq 'meter-uia-response') 'one-shot wrong owner returns unavailable'
    New-Item -ItemType File -Path (Join-Path $Folder 'stop.flag') | Out-Null
    Assert ($null -eq (Read-ResponseConfig)) 'stop flag gates work'
    $out = & $scriptPath -Folder $Folder | ConvertFrom-Json
    Assert ($out.state -eq 'unavailable' -and $null -eq $out.responseId) 'closed scope never zero'
    Remove-Item -LiteralPath (Join-Path $Folder 'stop.flag')
    $config.schema = 'private text'
    $config | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Folder 'usage-config.json') -Encoding UTF8
    $out = & $scriptPath -Folder $Folder | ConvertFrom-Json
    Assert ($out.state -eq 'error' -and $out.detail -eq 'UIA response probe failed (config-invalid).') 'safe explicit configuration failure code'

} finally { Remove-Item -LiteralPath $root -Recurse -Force }
Write-Output "PASS: $count UIA response selection/config/ownership assertions"
