# Resolve the per-user skills checkout; read-only unless -Clone is explicitly supplied.
# RepoUrl selects the source, ClonePath overrides the destination, ProfileRoot supports portable profiles/tests.
# -Clone creates only a missing selected checkout; it never installs, moves, resets, deletes, commits or pushes.
[CmdletBinding()]
param(
    [string]$RepoUrl = 'https://github.com/citsuresh/Visual-Studio-Copilot-Skills.git',
    [string]$ClonePath,
    [switch]$Clone,
    [string]$ProfileRoot
)
$ErrorActionPreference = 'Stop'
if (-not $ProfileRoot) { $ProfileRoot = $env:USERPROFILE }
if (-not $ProfileRoot -or -not [IO.Path]::IsPathRooted($ProfileRoot)) { throw 'ProfileRoot must be an absolute local profile path.' }
$profileRootPath = [IO.Path]::GetFullPath($ProfileRoot)
$defaultPath = Join-Path $profileRootPath '.copilot\toolkits\Visual-Studio-Copilot-Skills'
$recordPath = Join-Path $profileRootPath '.copilot\skills-source.json'
$recordState = 'Missing'
if ($ClonePath) {
    if (-not [IO.Path]::IsPathRooted($ClonePath)) { throw 'ClonePath must be absolute.' }
    $selected = [IO.Path]::GetFullPath($ClonePath)
    $recordState = 'Override'
} else {
    $selected = $defaultPath
    if (Test-Path -LiteralPath $recordPath) {
        try {
            if ((Get-Item -LiteralPath $recordPath).Length -gt 4096) { throw 'Source record exceeds its size limit.' }
            $record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
            if ($record.schema -ne 1 -or $record.skillsRepo -isnot [string] -or
                -not [IO.Path]::IsPathRooted($record.skillsRepo)) { throw 'Invalid source record fields.' }
        } catch {
            throw 'The local skills-source.json is invalid or unreadable. Repair it or supply an explicit ClonePath.'
        }
        if (Test-Path -LiteralPath $record.skillsRepo) {
            $selected = [IO.Path]::GetFullPath($record.skillsRepo)
            $recordState = 'Recorded'
        } else { $recordState = 'Stale' }
    }
}
function Invoke-SourceGit([string[]]$Arguments) {
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $lines = @(& git @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previousPreference }
    return [pscustomobject]@{ ExitCode = $exitCode; Lines = $lines }
}
$created = $false
if (-not (Test-Path -LiteralPath $selected)) {
    if (-not $Clone) {
        return [pscustomobject]@{ State = 'NotCloned'; SourcePath = $selected; RecordState = $recordState;
            Created = $false; Detail = 'Install/update may clone this destination; checking alone writes nothing.' }
    }
    $null = Get-Command git -ErrorAction Stop
    New-Item -ItemType Directory -Path (Split-Path -Parent $selected) -Force | Out-Null
    $cloneResult = Invoke-SourceGit @('clone', '--quiet', '--', $RepoUrl, $selected)
    if ($cloneResult.ExitCode -ne 0) {
        throw "Git clone failed (exit $($cloneResult.ExitCode)). Check repository access and the selected destination; no installation was attempted."
    }
    $created = $true
}
if (-not (Test-Path -LiteralPath (Join-Path $selected 'Install-Skills.ps1') -PathType Leaf)) {
    throw 'The selected destination exists but is not a skills checkout. Choose another destination; nothing was overwritten.'
}
$null = Get-Command git -ErrorAction Stop
$rootResult = Invoke-SourceGit @('-C', $selected, 'rev-parse', '--show-toplevel')
if ($rootResult.ExitCode -ne 0 -or $rootResult.Lines.Count -ne 1 -or
    [IO.Path]::GetFullPath([string]$rootResult.Lines[0]).TrimEnd('\') -ine $selected.TrimEnd('\')) {
    throw 'The selected destination is not the root of a Git checkout. Choose or repair the source location.'
}
$originResult = Invoke-SourceGit @('-C', $selected, 'remote', 'get-url', 'origin')
if ($originResult.ExitCode -ne 0 -or $originResult.Lines.Count -ne 1) { throw 'The selected checkout has no readable origin remote. Repair it before updating.' }
$verifyUrl = $PSBoundParameters.ContainsKey('RepoUrl') -or $recordState -in @('Missing', 'Stale')
if ($verifyUrl -and ([string]$originResult.Lines[0]).TrimEnd('/') -cne $RepoUrl.TrimEnd('/')) {
    throw 'The selected checkout origin does not match the requested repository. Choose another destination or explicitly select its repository; the checkout was left in place and installation was not attempted.'
}
return [pscustomobject]@{ State = 'Ready'; SourcePath = $selected; RecordState = $recordState;
    Created = $created; Detail = 'Use this checkout without moving it; Install-Skills.ps1 records its path after installation.' }
