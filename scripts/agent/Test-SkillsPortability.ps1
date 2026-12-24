# Purpose: test checkout discovery, permission-gated cloning and portable Bootstrap text offline.
# Parameters: RepoRoot selects source or a reviewed draft.
# Modifies only an owned disposable fixture under RepoRoot; uses local Git fixtures, not GitHub or installed skills.
[CmdletBinding()]
param([string]$RepoRoot)
$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
$helper = Join-Path $RepoRoot 'install-skills\scripts\Resolve-SkillsSource.ps1'
$graphSkill = Join-Path $RepoRoot 'project-memory-management-graph\SKILL.md'
$fixture = Join-Path $RepoRoot ('portability-fixture-' + [guid]::NewGuid().ToString('N'))
$originalProfile = $env:USERPROFILE
$count = 0
function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
    $script:count++
}
function Assert-Throws([scriptblock]$Action, [string]$Expected) {
    $message = $null
    try { & $Action | Out-Null } catch { $message = $_.Exception.Message }
    Assert-True ($message -and $message.Contains($Expected)) "Expected error: $Expected; received: $message"
}
function Invoke-FixtureGit([string[]]$Arguments) {
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& git @Arguments 2>&1)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($code -ne 0) { throw "Fixture Git failed: $($output -join '; ')" }
}
function Write-Record([string]$ProfilePath, [string]$SourcePath) {
    $record = Join-Path $ProfilePath '.copilot\skills-source.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $record) -Force | Out-Null
    @{ schema = 1; skillsRepo = $SourcePath } | ConvertTo-Json | Set-Content -LiteralPath $record
}
try {
    New-Item -ItemType Directory -Path $fixture | Out-Null
    $firstProfile = Join-Path $fixture 'profile one'
    $secondProfile = Join-Path $fixture 'profile two'
    $result = & $helper -ProfileRoot $firstProfile
    Assert-True ($result.State -eq 'NotCloned' -and -not $result.Created) 'Missing source is a proposed setup, not success.'
    Assert-True ($result.SourcePath -eq (Join-Path $firstProfile '.copilot\toolkits\Visual-Studio-Copilot-Skills')) 'Default destination belongs to the current profile.'
    Assert-True (-not (Test-Path -LiteralPath $firstProfile)) 'Read-only missing-source check creates no folders.'
    $second = & $helper -ProfileRoot $secondProfile
    Assert-True ($second.SourcePath -ne $result.SourcePath -and -not (Test-Path -LiteralPath $secondProfile)) 'A second profile has an independent, nonmutating destination.'

    $seed = Join-Path $fixture 'local source'
    Invoke-FixtureGit @('init', '--quiet', $seed)
    Invoke-FixtureGit @('-C', $seed, 'config', 'core.hooksPath', (Join-Path $fixture 'no-hooks'))
    Invoke-FixtureGit @('-C', $seed, 'remote', 'add', 'origin', 'https://example.invalid/fork.git')
    'throw "Fixture installer must never be invoked."' | Set-Content -LiteralPath (Join-Path $seed 'Install-Skills.ps1')
    Invoke-FixtureGit @('-C', $seed, 'add', 'Install-Skills.ps1')
    Invoke-FixtureGit @('-C', $seed, '-c', 'user.name=Offline fixture', '-c', 'user.email=fixture@example.invalid', '-c', 'commit.gpgsign=false', 'commit', '--quiet', '-m', 'Offline fixture')
    $result = & $helper -ProfileRoot $firstProfile -RepoUrl $seed -Clone
    Assert-True ($result.State -eq 'Ready' -and $result.Created -and (Test-Path -LiteralPath (Join-Path $result.SourcePath 'Install-Skills.ps1'))) 'Explicit clone produces a verified local checkout with spaces in its path.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $firstProfile '.copilot\skills-source.json')) -and -not (Test-Path -LiteralPath (Join-Path $firstProfile '.copilot\skills'))) 'Clone alone neither installs skills nor writes the installer-owned source record.'
    $again = & $helper -ProfileRoot $firstProfile -RepoUrl $seed -Clone
    Assert-True ($again.State -eq 'Ready' -and -not $again.Created) 'Approved clone is idempotent for a matching destination.'
    Assert-Throws { & $helper -ProfileRoot $firstProfile } 'origin does not match'

    Write-Record $secondProfile $seed
    $recorded = & $helper -ProfileRoot $secondProfile
    Assert-True ($recorded.SourcePath -eq $seed -and $recorded.RecordState -eq 'Recorded' -and -not $recorded.Created) 'Valid recorded developer checkout and its existing fork are reused without moving them.'
    'uncommitted fixture edit' | Add-Content -LiteralPath (Join-Path $seed 'Install-Skills.ps1')
    $dirtyBefore = Get-Content -LiteralPath (Join-Path $seed 'Install-Skills.ps1') -Raw
    $dirty = & $helper -ProfileRoot $secondProfile -Clone
    Assert-True ($dirty.State -eq 'Ready' -and -not $dirty.Created -and (Get-Content -LiteralPath (Join-Path $seed 'Install-Skills.ps1') -Raw) -eq $dirtyBefore) 'Reuse never pulls, resets or changes dirty tracked files, even with clone permission.'
    $recordFile = Join-Path $secondProfile '.copilot\skills-source.json'
    $recordBefore = Get-Content -LiteralPath $recordFile -Raw
    Assert-Throws { & $helper -ProfileRoot $secondProfile -RepoUrl 'https://example.invalid/different.git' -Clone } 'origin does not match'
    Assert-True ((Get-Content -LiteralPath $recordFile -Raw) -eq $recordBefore) 'Origin conflict leaves the source record unchanged.'

    Write-Record $secondProfile (Join-Path $fixture 'missing old checkout')
    $staleBefore = Get-Content -LiteralPath $recordFile -Raw
    $stale = & $helper -ProfileRoot $secondProfile
    Assert-True ($stale.State -eq 'NotCloned' -and $stale.RecordState -eq 'Stale' -and $stale.SourcePath -eq (Join-Path $secondProfile '.copilot\toolkits\Visual-Studio-Copilot-Skills')) 'Missing recorded checkout selects the portable default and reports staleness.'
    Assert-True ((Get-Content -LiteralPath $recordFile -Raw) -eq $staleBefore -and -not (Test-Path -LiteralPath (Split-Path -Parent $stale.SourcePath))) 'Stale-record checking is nonmutating.'
    '{broken' | Set-Content -LiteralPath $recordFile
    Assert-Throws { & $helper -ProfileRoot $secondProfile } 'invalid or unreadable'
    $override = & $helper -ProfileRoot $secondProfile -ClonePath $seed
    Assert-True ($override.State -eq 'Ready' -and $override.RecordState -eq 'Override') 'An explicit verified location can recover from malformed local metadata.'

    $conflict = Join-Path $fixture 'occupied destination'
    New-Item -ItemType Directory -Path $conflict | Out-Null
    'preserve' | Set-Content -LiteralPath (Join-Path $conflict 'user.txt')
    Assert-Throws { & $helper -ProfileRoot $secondProfile -ClonePath $conflict -RepoUrl $seed -Clone } 'not a skills checkout'
    Assert-True ((Get-Content -LiteralPath (Join-Path $conflict 'user.txt') -Raw).Trim() -eq 'preserve') 'Conflicting destination is never overwritten.'
    Assert-Throws { & $helper -ProfileRoot $secondProfile -ClonePath (Join-Path $fixture 'failed clone') -RepoUrl (Join-Path $fixture 'absent remote') -Clone } 'Git clone failed (exit'

    $nested = Join-Path $seed 'nested'
    New-Item -ItemType Directory -Path $nested | Out-Null
    'fixture' | Set-Content -LiteralPath (Join-Path $nested 'Install-Skills.ps1')
    Assert-Throws { & $helper -ProfileRoot $firstProfile -ClonePath $nested } 'not the root of a Git checkout'
    Invoke-FixtureGit @('-C', $seed, 'remote', 'set-url', 'origin', 'https://example.invalid/another-fork.git')
    Write-Record $secondProfile $seed
    Assert-True ((& $helper -ProfileRoot $secondProfile).State -eq 'Ready') 'A recorded fork works without an explicit URL override.'
    Assert-Throws { & $helper -ProfileRoot $secondProfile -RepoUrl 'https://example.invalid/official.git' } 'origin does not match'

    $text = Get-Content -LiteralPath $graphSkill -Raw
    $block = [regex]::Match($text, '(?s)```powershell\s+(\$resolvedWrapper = .*?)\s+```')
    Assert-True $block.Success 'Bootstrap contains its executable portable-path preparation block.'
    $prepare = [scriptblock]::Create($block.Groups[1].Value)
    foreach ($profilePath in @($firstProfile, $secondProfile)) {
        $env:USERPROFILE = $profilePath
        $expectedWrapper = Join-Path $profilePath '.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1'
        New-Item -ItemType Directory -Path (Split-Path -Parent $expectedWrapper) -Force | Out-Null
        'fixture' | Set-Content -LiteralPath $expectedWrapper
        . $prepare
        Assert-True ($wrapperAvailable -and $resolvedWrapper -eq $expectedWrapper) 'Wrapper resolution verifies the current profile, including spaces.'
        Assert-True ($portableInvocation.Contains('$env:USERPROFILE') -and -not $portableInvocation.Contains($profilePath)) 'Generated invocation preserves its profile expression, not a machine path.'
        Remove-Item -LiteralPath $expectedWrapper
        . $prepare
        Assert-True (-not $wrapperAvailable) 'Missing wrapper is not reported as ready.'
    }
    Write-Output "PASS: $count portability assertions (local-only fixtures; installed skills unchanged)."
} finally {
    $env:USERPROFILE = $originalProfile
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
