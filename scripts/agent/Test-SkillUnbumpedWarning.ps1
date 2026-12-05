<#
.SYNOPSIS
    Offline test of the "changed but not bumped" warning of scripts\Update-SkillsIndex.ps1 (-WarnUnbumped for staged files,
    -WarnUnbumpedFrom for a pushed range): it must fire for SKILL.md and for a file under <skill>\references (not changelog.md)
    and stay quiet when the version was raised. Throw-away git repos in the temp folder; touches nothing in the real repo.
#>
$ErrorActionPreference = 'Stop'
$generator = (Resolve-Path (Join-Path $PSScriptRoot '..\Update-SkillsIndex.ps1')).Path
$base = Join-Path ([IO.Path]::GetTempPath()) ('unbumped-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $base)
$script:assertions = 0
function Assert-True([bool]$Condition, [string]$Message) { $script:assertions++; if (-not $Condition) { throw $Message } }
$utf8 = New-Object Text.UTF8Encoding($false)

function Invoke-Git([string]$Root, [string[]]$GitArgs) {
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { & git -C $Root @GitArgs 2>&1 | Out-Null } finally { $ErrorActionPreference = $saved }
}
function Write-Text([string]$Root, [string]$Rel, [string]$Text) {
    $full = Join-Path $Root $Rel
    $dir = Split-Path -Parent $full
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    [IO.File]::WriteAllText($full, ($Text -replace "`r?`n", "`r`n"), $utf8)
}
function New-Repo([string]$Name) {
    $root = Join-Path $base $Name
    [void](New-Item -ItemType Directory -Path $root)
    Write-Text $root 'demo\SKILL.md' "---`nname: demo`ndescription: 'Demo.'`n---`n- ``CURRENT_SKILL_VERSION = 1``.`n- Changelog: see references.`n"
    Write-Text $root 'demo\references\changelog.md' "- v1 - First.`n"
    Write-Text $root 'demo\references\steps.md' "Step text.`n"
    Invoke-Git $root @('init', '-q')
    Invoke-Git $root @('config', 'user.email', 'test@example.invalid'); Invoke-Git $root @('config', 'user.name', 'Test'); Invoke-Git $root @('config', 'core.autocrlf', 'false')
    Invoke-Git $root @('add', '-A'); Invoke-Git $root @('commit', '-q', '-m', 'base')
    return $root
}
function Get-StagedWarning([string]$Root) {
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $generator -RepoRoot $Root -Check -WarnUnbumped 2>&1 | Out-String) } finally { $ErrorActionPreference = $saved }
    return $out
}
function Get-RangeWarning([string]$Root, [string]$From) {
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $generator -RepoRoot $Root -Check -WarnUnbumpedFrom $From -WarnUnbumpedTo HEAD 2>&1 | Out-String) } finally { $ErrorActionPreference = $saved }
    return $out
}

try {
    # references file changed, no bump: warns (staged)
    $r = New-Repo 'ref-staged'
    Write-Text $r 'demo\references\steps.md' "Step text, changed.`n"; Invoke-Git $r @('add', '--', 'demo/references/steps.md')
    Assert-True ((Get-StagedWarning $r) -match 'WARNING: demo/SKILL\.md .*references.*still 1') 'A staged change under references must warn when the version is unchanged.'

    # only changelog.md changed: quiet
    $r = New-Repo 'changelog-only'
    Write-Text $r 'demo\references\changelog.md' "- v1 - First, reworded.`n"; Invoke-Git $r @('add', '--', 'demo/references/changelog.md')
    Assert-True (-not ((Get-StagedWarning $r) -match 'CURRENT_SKILL_VERSION is still')) 'A change to references/changelog.md alone must not warn.'

    # references changed and version raised: quiet
    $r = New-Repo 'ref-bumped'
    Write-Text $r 'demo\references\steps.md' "Step text, changed.`n"
    $sk = [IO.File]::ReadAllText((Join-Path $r 'demo\SKILL.md')).Replace('CURRENT_SKILL_VERSION = 1', 'CURRENT_SKILL_VERSION = 2')
    [IO.File]::WriteAllText((Join-Path $r 'demo\SKILL.md'), $sk, $utf8)
    Write-Text $r 'demo\references\changelog.md' "- v2 - Second.`n- v1 - First.`n"
    Invoke-Git $r @('add', '--', 'demo/references/steps.md', 'demo/SKILL.md', 'demo/references/changelog.md')
    Assert-True (-not ((Get-StagedWarning $r) -match 'CURRENT_SKILL_VERSION is still')) 'A references change with a raised version must not warn.'

    # SKILL.md changed, no bump: still warns, once
    $r = New-Repo 'skill-staged'
    Write-Text $r 'demo\SKILL.md' "---`nname: demo`ndescription: 'Demo.'`n---`n- ``CURRENT_SKILL_VERSION = 1``.`n- Changelog: see references (edited).`n"
    Write-Text $r 'demo\references\steps.md' "Step text, changed.`n"
    Invoke-Git $r @('add', '--', 'demo/SKILL.md', 'demo/references/steps.md')
    $w = Get-StagedWarning $r
    Assert-True (([regex]::Matches($w, 'CURRENT_SKILL_VERSION is still')).Count -eq 1) "SKILL.md plus references changed without a bump must give exactly one warning: $w"

    # pushed range
    $r = New-Repo 'range'
    Write-Text $r 'demo\references\steps.md' "Step text, changed.`n"; Invoke-Git $r @('add', '-A'); Invoke-Git $r @('commit', '-q', '-m', 'ref edit')
    Assert-True ((Get-RangeWarning $r 'HEAD~1') -match 'WARNING: demo/SKILL\.md .*in this push.*still 1') 'A pushed change under references without a bump must warn.'
    Assert-True (-not ((Get-RangeWarning $r 'HEAD') -match 'CURRENT_SKILL_VERSION is still')) 'An empty range must not warn.'
}
finally {
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { if (Test-Path -LiteralPath $base) { Get-ChildItem -LiteralPath $base -Recurse -Force -File | ForEach-Object { $_.IsReadOnly = $false }; [IO.Directory]::Delete($base, $true) } } catch { }
    $ErrorActionPreference = $saved
}
Write-Host "PASS: $script:assertions assertions; the unbumped warning fires for SKILL.md and for files under references (staged and pushed range), once per skill, and stays quiet for changelog.md alone or a raised version. Real repo untouched."
