<#
.SYNOPSIS
    Self-check of the skills repo: run it before every commit. Prints one line per problem and exits 1 on any FAIL.

.DESCRIPTION
    Read-only (it changes nothing). Checks, over the files git knows (tracked, plus untracked and not ignored):
      line-endings   .md, .ps1 and .json files must be CRLF (see .gitattributes). A lone line feed is a FAIL in a file that is new or
                     changed (git status), and one WARN line for unchanged legacy files (git does not see a difference there).
      control-chars  a control character other than tab, CR and LF in those files is a FAIL (a Python or PowerShell escape such as
                     \a once put a bell character into a skill file).
      encoding       WARN: a .ps1 with non-ASCII text and no BOM is read as ANSI by Windows PowerShell 5.1.
      parse          every .ps1 must parse (Windows PowerShell parser).
      front-matter   every <skill>\SKILL.md starts with --- and has name (equal to its folder) and description.
      version        a skill with CURRENT_SKILL_VERSION = N needs a changelog line "- vN" (in SKILL.md or in <skill>\references\changelog.md), no changelog line newer than N, and the
                     same N in skills-index.json. When scripts\Update-SkillsIndex.ps1 exists it is also run with -Check, so a stale
                     whatsNew (changelog wording changed without a new version) is a FAIL too.
      scripts-index  every row of docs\SCRIPTS.md has five columns and points to an existing file.
      links          relative markdown links in .md files (outside code) must resolve.
      personal-data  in tracked text files: no per-user profile path, no word equal to the current Windows user name (4+ characters)
                     and no configured git e-mail address (local or global; public/example addresses are skipped). Values are read at
                     run time, none is stored here. The generated .github\copilot-instructions.md is exempt, as the Bootstrap writes it.
      tests          with -RunTests: runs all offline scripts\agent\Test-*.ps1 and FAILs on a non-zero exit.
                     -RunRoutineTests skips the checker and version-warning fixture-repository suites; run those when
                     infrastructure changes or use -RunTests before a commit. Both modes exclude Test-UiMapNavigation.ps1,
                     which requires distinct live VS targets and hands-off approval. Skipped routine suites are reported.

.PARAMETER Root
    Repo root (default: the folder above this script).

.PARAMETER RunTests
    Also run all offline test suites. Takes precedence over RunRoutineTests.

.PARAMETER AsJson
    Print the results as JSON (exit code unchanged), including SkippedTests.

.PARAMETER RunRoutineTests
    Also run routine offline suites, excluding Test-CheckRepo.ps1 and Test-SkillUnbumpedWarning.ps1.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Check-Repo.ps1
#>
[CmdletBinding()]
param(
    [string]$Root,
    [switch]$RunTests,
    [switch]$AsJson,
    [switch]$RunRoutineTests
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
$Root = (Resolve-Path -LiteralPath $Root).Path

$results = New-Object System.Collections.ArrayList
$passes = [ordered]@{}
function Add-Result([string]$Level, [string]$Check, [string]$Message) { [void]$results.Add([pscustomobject]@{ Level = $Level; Check = $Check; Message = $Message }) }
function Add-Pass([string]$Check, [int]$Count) { if ($passes.Contains($Check)) { $passes[$Check] += $Count } else { $passes[$Check] = $Count } }

function Get-GitLines([string[]]$GitArgs) {
    # git prints UTF-8 file names; read them as UTF-8, not as the console code page.
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; $savedEncoding = [Console]::OutputEncoding
    try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false); $out = @(& git -C $Root -c core.quotepath=off @GitArgs 2>$null); $code = $LASTEXITCODE } finally { $ErrorActionPreference = $saved; [Console]::OutputEncoding = $savedEncoding }
    if ($code -ne 0) { throw "git $($GitArgs -join ' ') failed in $Root (exit $code). Run this script inside the repo clone." }
    return @($out | ForEach-Object { "$_" } | Where-Object { $_ })
}

$latin1 = [Text.Encoding]::GetEncoding(28591)
$files = @((Get-GitLines @('ls-files')) + (Get-GitLines @('ls-files', '--others', '--exclude-standard')) | Sort-Object -Unique)
$existing = New-Object System.Collections.ArrayList
foreach ($rel in $files) {
    if ($rel.StartsWith('"')) { Add-Result 'WARN' 'files' "Skipped a file name that git quoted ($rel): rename it to plain ASCII."; continue }
    if (Test-Path -LiteralPath (Join-Path $Root $rel) -PathType Leaf) { [void]$existing.Add($rel) }
}
$textExtensions = @('.md', '.ps1', '.json')
$changed = @{}
foreach ($statusLine in (Get-GitLines @('status', '--porcelain', '--untracked-files=all'))) {
    if ($statusLine.Length -lt 4) { continue }
    $changedPath = $statusLine.Substring(3)
    if ($changedPath -match ' -> ') { $changedPath = ($changedPath -split ' -> ')[-1] }
    $changed[$changedPath.Trim('"')] = $true
}
$legacyLf = New-Object System.Collections.ArrayList

# ---- line endings, control characters, encoding, parse ----
foreach ($rel in $existing) {
    $ext = [IO.Path]::GetExtension($rel).ToLowerInvariant()
    if ($textExtensions -notcontains $ext) { continue }
    $full = Join-Path $Root $rel
    $bytes = [IO.File]::ReadAllBytes($full)
    $text = $latin1.GetString($bytes)
    $lone = ([regex]::Matches($text, '(?<!\r)\n')).Count
    $ctl = ([regex]::Matches($text, '[\x00-\x08\x0b\x0c\x0e-\x1f]')).Count
    if ($lone -gt 0 -and $changed.ContainsKey($rel)) { Add-Result 'FAIL' 'line-endings' "$rel is new or changed and has $lone line feed(s) without a carriage return; the repo uses CRLF. Convert the file to CRLF." }
    elseif ($lone -gt 0) { [void]$legacyLf.Add($rel) }
    else { Add-Pass 'line-endings' 1 }
    if ($ctl -gt 0) { Add-Result 'FAIL' 'control-chars' "$rel has $ctl control character(s), often from a backslash escape such as \a or \t in a script that wrote the file. Find them with a byte scan and remove them." } else { Add-Pass 'control-chars' 1 }
    if ($ext -eq '.ps1') {
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        if (-not $hasBom -and [regex]::IsMatch($text, '[\x80-\xff]')) { Add-Result 'WARN' 'encoding' "$rel has non-ASCII text and no BOM; Windows PowerShell 5.1 reads it as ANSI. Save it as UTF-8 with BOM, or use ASCII only." } else { Add-Pass 'encoding' 1 }
        $tokens = $null; $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($full, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors -and $parseErrors.Count -gt 0) {
            $first = $parseErrors[0]
            Add-Result 'FAIL' 'parse' "$rel does not parse (line $($first.Extent.StartLineNumber): $($first.Message)). Fix the syntax error."
        } else { Add-Pass 'parse' 1 }
    }
}

if ($legacyLf.Count -gt 0) {
    $shown = (@($legacyLf | Select-Object -First 3) -join ', ')
    Add-Result 'WARN' 'line-endings' "$($legacyLf.Count) unchanged file(s) have LF line endings (for example $shown). Git sees no difference, so this is harmless; convert them to CRLF in a commit of their own if you want them uniform."
}

# ---- skills: front matter, version, changelog, index ----
$indexSkills = $null
$indexPath = Join-Path $Root 'skills-index.json'
if (Test-Path -LiteralPath $indexPath) {
    try { $indexSkills = ([IO.File]::ReadAllText($indexPath).TrimStart([char]0xFEFF) | ConvertFrom-Json).skills } catch { Add-Result 'FAIL' 'version' "skills-index.json does not parse ($($_.Exception.Message)). Run scripts\Update-SkillsIndex.ps1." }
} else { Add-Result 'FAIL' 'version' 'skills-index.json is missing. Run scripts\Update-SkillsIndex.ps1.' }

$generator = Join-Path $Root 'scripts\Update-SkillsIndex.ps1'
if (Test-Path -LiteralPath $generator) {
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $genOut = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $generator -RepoRoot $Root -Check 2>&1); $genCode = $LASTEXITCODE } finally { $ErrorActionPreference = $saved }
    if ($genCode -ne 0) { Add-Result 'FAIL' 'version' "skills-index.json is out of date ($((@($genOut | Select-Object -Last 1) -join '').Trim())). Run scripts\Update-SkillsIndex.ps1 and commit skills-index.json." }
    else { Add-Pass 'version' 1 }
}

foreach ($skillFile in @(Get-ChildItem -LiteralPath $Root -Directory | ForEach-Object { Join-Path $_.FullName 'SKILL.md' } | Where-Object { Test-Path -LiteralPath $_ })) {
    $skill = Split-Path -Leaf (Split-Path -Parent $skillFile)
    $text = [IO.File]::ReadAllText($skillFile).TrimStart([char]0xFEFF)
    $front = [regex]::Match($text, '(?s)\A---\r?\n(.*?)\r?\n---')
    if (-not $front.Success) { Add-Result 'FAIL' 'front-matter' "$skill\SKILL.md does not start with a --- front-matter block. Add name and description." }
    else {
        $nameMatch = [regex]::Match($front.Groups[1].Value, '(?m)^name:\s*(\S.*?)\s*$')
        $hasDescription = [regex]::IsMatch($front.Groups[1].Value, '(?m)^description:\s*\S')
        if (-not $nameMatch.Success -or $nameMatch.Groups[1].Value -ne $skill) { Add-Result 'FAIL' 'front-matter' "$skill\SKILL.md front matter needs name: $skill." }
        elseif (-not $hasDescription) { Add-Result 'FAIL' 'front-matter' "$skill\SKILL.md front matter has no description." }
        else { Add-Pass 'front-matter' 1 }
    }
    $versionMatch = [regex]::Match($text, 'CURRENT_SKILL_VERSION\s*=\s*(\d+)')
    if (-not $versionMatch.Success) { continue }
    $current = [int]$versionMatch.Groups[1].Value
    $changelogText = $text
    $refChangelog = Join-Path (Join-Path (Split-Path -Parent $skillFile) 'references') 'changelog.md'
    if (Test-Path -LiteralPath $refChangelog) { $changelogText += "`n" + [IO.File]::ReadAllText($refChangelog) }
    $entries = @([regex]::Matches($changelogText, '(?m)^\s*-\s*v(\d+)\b') | ForEach-Object { [int]$_.Groups[1].Value })
    if ($entries -notcontains $current) { Add-Result 'FAIL' 'version' "$skill is v$current but its changelog has no '- v$current' line. Add one (its first sentence becomes whatsNew in the index)." }
    elseif (@($entries | Where-Object { $_ -gt $current }).Count -gt 0) { Add-Result 'FAIL' 'version' "$skill changelog has an entry newer than CURRENT_SKILL_VERSION = $current. Raise the version or remove the entry." }
    else { Add-Pass 'version' 1 }
    if ($null -ne $indexSkills) {
        $entry = $indexSkills.PSObject.Properties[$skill]
        if (-not $entry) { Add-Result 'FAIL' 'version' "skills-index.json has no entry for $skill. Run scripts\Update-SkillsIndex.ps1." }
        elseif ([int]$entry.Value.version -ne $current) { Add-Result 'FAIL' 'version' "skills-index.json says v$($entry.Value.version) for $skill but SKILL.md says v$current. Run scripts\Update-SkillsIndex.ps1." }
        elseif (-not "$($entry.Value.whatsNew)".Trim()) { Add-Result 'WARN' 'version' "skills-index.json has an empty whatsNew for $skill. Make the first sentence of its v$current changelog line a short sentence." }
        else { Add-Pass 'version' 1 }
    }
}

# ---- docs\SCRIPTS.md ----
$scriptsIndex = Join-Path $Root 'docs\SCRIPTS.md'
if (Test-Path -LiteralPath $scriptsIndex) {
    foreach ($line in @([IO.File]::ReadAllLines($scriptsIndex))) {
        if ($line -notmatch '^\| `([^`]+)`') { continue }
        $path = $Matches[1]
        $columns = @($line -split '(?<!\\)\|').Count - 2
        if ($columns -ne 5) { Add-Result 'FAIL' 'scripts-index' "docs\SCRIPTS.md row for $path has $columns columns; it needs five (script, purpose, how to call, read-only or modifies, date)." }
        elseif (-not (Test-Path -LiteralPath (Join-Path $Root $path))) { Add-Result 'FAIL' 'scripts-index' "docs\SCRIPTS.md points to $path, which does not exist. Fix the path or remove the row (ask the person first: rows are never deleted without approval)." }
        else { Add-Pass 'scripts-index' 1 }
    }
}

# ---- markdown links ----
foreach ($rel in $existing) {
    if ([IO.Path]::GetExtension($rel).ToLowerInvariant() -ne '.md') { continue }
    $full = Join-Path $Root $rel
    $text = [IO.File]::ReadAllText($full)
    $text = [regex]::Replace($text, '(?s)```.*?```', '')
    $text = [regex]::Replace($text, '`[^`\r\n]*`', '')
    foreach ($m in [regex]::Matches($text, '\]\(<?([^)\s>]+)>?\)')) {
        $target = $m.Groups[1].Value
        if ($target -match '^(?i:[a-z][a-z0-9+.-]*:|#|%)') { continue }
        $target = ($target -split '#')[0]
        if (-not $target) { continue }
        $target = [Uri]::UnescapeDataString($target)
        $resolved = $null
        try { $resolved = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $full) $target)) } catch { }
        if (-not $resolved -or -not (Test-Path -LiteralPath $resolved)) { Add-Result 'FAIL' 'links' "$rel links to '$target', which does not exist. Fix the link or add the file." } else { Add-Pass 'links' 1 }
    }
}

# ---- personal data ----
# Nothing personal is stored in this script: the user name and the e-mail addresses are read from this machine at run time.
$exempt = @('.github/copilot-instructions.md')
$patterns = New-Object System.Collections.ArrayList
[void]$patterns.Add(@{ Name = 'a per-user profile path'; Regex = '(?i)[a-z]:\\Users\\(?!<|%|\$|\{|\*|Public\\|Default\\|All Users)[^\\\s`''"<>|]+' })
if ($env:USERNAME -and $env:USERNAME.Length -ge 4) {
    [void]$patterns.Add(@{ Name = 'the current user name'; Regex = '(?i)(?<![A-Za-z0-9])' + [regex]::Escape($env:USERNAME) + '(?![A-Za-z0-9])' })
}
$mailSeen = @{}
foreach ($scope in @('--local', '--global')) {
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $mail = ("$(& git -C $Root config $scope user.email 2>$null)").Trim() } finally { $ErrorActionPreference = $saved }
    if ($mail -and $mail -match '^[^@\s]+@[^@\s]+$' -and $mail -notmatch '(?i)@(example\.(com|org|net)|users\.noreply\.github\.com|localhost)$' -and $mail -notmatch '(?i)^(noreply|no-reply)@' -and -not $mailSeen.ContainsKey($mail.ToLowerInvariant())) {
        $mailSeen[$mail.ToLowerInvariant()] = $true
        [void]$patterns.Add(@{ Name = 'a configured git e-mail address'; Regex = '(?i)' + [regex]::Escape($mail) })
    }
}
foreach ($rel in $existing) {
    if ($exempt -contains $rel) { continue }
    $full = Join-Path $Root $rel
    if ((Get-Item -LiteralPath $full).Length -gt 5MB) { continue }
    $bytes = [IO.File]::ReadAllBytes($full)
    if ([Array]::IndexOf($bytes, [byte]0) -ge 0) { continue }
    $text = [Text.Encoding]::UTF8.GetString($bytes)
    $clean = $true
    foreach ($p in $patterns) {
        $hit = [regex]::Match($text, $p.Regex)
        if ($hit.Success) {
            $lineNumber = ($text.Substring(0, $hit.Index) -split "`n").Count
            Add-Result 'FAIL' 'personal-data' "$rel line $lineNumber has $($p.Name). Replace it with a placeholder (%USERPROFILE%, <user>) or remove it."
            $clean = $false
        }
    }
    if ($clean) { Add-Pass 'personal-data' 1 }
}

# ---- tests (optional) ----
$skippedTests = @()
if ($RunTests -or $RunRoutineTests) {
    $specialSuites = @('Test-CheckRepo.ps1', 'Test-SkillUnbumpedWarning.ps1')
    $viaCommand = @(
        'Test-IdleChatRename.ps1',
        'Test-InstallSkillsCredential.ps1',
        'Test-PushbulletNotification.ps1',
        'Test-ReadAloud.ps1',
        'Test-ReadCopilotReply.ps1',
        'Test-WatcherProgress.ps1'
    )
    foreach ($suite in @(Get-ChildItem -LiteralPath (Join-Path $Root 'scripts\agent') -Filter 'Test-*.ps1' -File | Where-Object { $_.Name -ne 'Test-UiMapNavigation.ps1' } | Sort-Object Name)) {
        if (-not $RunTests -and $specialSuites -contains $suite.Name) {
            $skippedTests += $suite.Name
            continue
        }
        $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try {
            if ($viaCommand -contains $suite.Name) { $out = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& '$($suite.FullName)'" 2>&1) }
            else { $out = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $suite.FullName 2>&1) }
            $code = $LASTEXITCODE
        } finally { $ErrorActionPreference = $saved }
        if ($code -ne 0) {
            $last = ("$($out | Select-Object -Last 1)").Trim(); if ($last.Length -gt 160) { $last = $last.Substring(0, 160) }
            Add-Result 'FAIL' 'tests' "$($suite.Name) exited $code ($last). Run it alone and fix the failing assertion."
        } else { Add-Pass 'tests' 1 }
    }
}

# ---- report ----
$fails = @($results | Where-Object { $_.Level -eq 'FAIL' })
$warns = @($results | Where-Object { $_.Level -eq 'WARN' })
if ($AsJson) {
    [pscustomobject]@{ Fail = $fails.Count; Warn = $warns.Count; Passed = $passes; Problems = @($results); SkippedTests = @($skippedTests) } | ConvertTo-Json -Depth 5
} else {
    foreach ($r in $results) { Write-Host ("{0}  {1}: {2}" -f $r.Level, $r.Check, $r.Message) }
    foreach ($suite in $skippedTests) { Write-Host "SKIP  tests: $suite (special-purpose; use -RunTests for the full offline check)." }
    foreach ($key in $passes.Keys) { Write-Host ("PASS  {0}: {1} checked" -f $key, $passes[$key]) }
    Write-Host ("CHECK-REPO: {0} FAIL, {1} WARN" -f $fails.Count, $warns.Count)
}
if ($fails.Count -gt 0) { exit 1 }
exit 0
