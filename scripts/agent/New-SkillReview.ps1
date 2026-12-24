# Purpose: create a review-only before/after tree and unified patch from an explicit file mapping.
# Parameters: SourceRoot, DraftRoot, new ReviewRoot, Mapping (repository-relative file => draft-relative file).
# Modifies only the new ReviewRoot; never applies, stages, installs or deletes source files.
param(
    [Parameter(Mandatory = $true)][string]$SourceRoot,
    [Parameter(Mandatory = $true)][string]$DraftRoot,
    [Parameter(Mandatory = $true)][string]$ReviewRoot,
    [Parameter(Mandatory = $true)][hashtable]$Mapping
)
$ErrorActionPreference = 'Stop'
$SourceRoot = [IO.Path]::GetFullPath($SourceRoot).TrimEnd('\')
$DraftRoot = [IO.Path]::GetFullPath($DraftRoot).TrimEnd('\')
$ReviewRoot = [IO.Path]::GetFullPath($ReviewRoot).TrimEnd('\')
if (-not (Test-Path -LiteralPath $SourceRoot -PathType Container) -or -not (Test-Path -LiteralPath $DraftRoot -PathType Container)) { throw 'SourceRoot and DraftRoot must be existing directories.' }
if ((Test-Path -LiteralPath $ReviewRoot) -or -not $Mapping.Count) { throw 'ReviewRoot must not already exist and Mapping must not be empty.' }
$files = @()
foreach ($relative in $Mapping.Keys) {
    $source = [IO.Path]::GetFullPath((Join-Path $SourceRoot $relative))
    $draft = [IO.Path]::GetFullPath((Join-Path $DraftRoot $Mapping[$relative]))
    if (-not $source.StartsWith($SourceRoot + '\', [StringComparison]::OrdinalIgnoreCase) -or
        -not $draft.StartsWith($DraftRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Mapping paths must remain within their selected roots.' }
    if (-not (Test-Path -LiteralPath $draft -PathType Leaf)) { throw "Draft file is missing: $relative" }
    $files += [pscustomobject]@{ Relative = $source.Substring($SourceRoot.Length + 1); Source = $source; Draft = $draft }
}
$before = Join-Path $ReviewRoot 'before'
$after = Join-Path $ReviewRoot 'after'
New-Item -ItemType Directory -Path $before, $after | Out-Null
foreach ($file in $files) {
    $destination = Join-Path $after $file.Relative
    New-Item -ItemType Directory -Path (Split-Path $destination -Parent) -Force | Out-Null
    Copy-Item -LiteralPath $file.Draft -Destination $destination
    if (Test-Path -LiteralPath $file.Source -PathType Leaf) {
        $destination = Join-Path $before $file.Relative
        New-Item -ItemType Directory -Path (Split-Path $destination -Parent) -Force | Out-Null
        Copy-Item -LiteralPath $file.Source -Destination $destination
    }
}
Push-Location $ReviewRoot
try {
    [string[]]$lines = & git --no-pager diff --no-index -- before after
    if ($LASTEXITCODE -gt 1) { throw 'Git could not generate the unified review patch.' }
    $patch = Join-Path $ReviewRoot 'changes.patch'
    [IO.File]::WriteAllText($patch, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
    Write-Output "REVIEW: $patch"
} finally { Pop-Location }
