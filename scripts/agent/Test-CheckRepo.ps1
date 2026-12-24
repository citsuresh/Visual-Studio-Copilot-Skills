<#
.SYNOPSIS
    Offline test of scripts\Check-Repo.ps1 against throw-away git repos in the temp folder: a clean repo passes, and each check fails
    (or warns) on the problem it is meant to catch. Touches nothing in the real repo.
#>
$ErrorActionPreference = 'Stop'
$checker = (Resolve-Path (Join-Path $PSScriptRoot '..\Check-Repo.ps1')).Path
$base = Join-Path ([IO.Path]::GetTempPath()) ('check-repo-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $base)
$script:assertions = 0
function Assert-True([bool]$Condition, [string]$Message) { $script:assertions++; if (-not $Condition) { throw $Message } }
$crlf = "`r`n"

function Write-FixtureFile([string]$Root, [string]$Rel, [string]$Text) {
    $full = Join-Path $Root $Rel
    $dir = Split-Path -Parent $full
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    [IO.File]::WriteAllText($full, ($Text -replace "`r?`n", $crlf), (New-Object Text.UTF8Encoding($false)))
}

$generatorSource = (Resolve-Path (Join-Path $PSScriptRoot '..\Update-SkillsIndex.ps1')).Path
function New-Fixture([string]$Name, [switch]$NoGenerator) {
    $root = Join-Path $base $Name
    [void](New-Item -ItemType Directory -Path $root)
    $skill = "---`nname: demo`ndescription: 'A demo skill.'`n---`n## Skill Version`n- ``CURRENT_SKILL_VERSION = 2``.`n- Changelog:`n  - v2 - Second version.`n  - v1 - First version.`nSee [the doc](../docs/NOTES.md).`n"
    Write-FixtureFile $root 'demo\SKILL.md' $skill
    Write-FixtureFile $root 'docs\NOTES.md' "# Notes`nText.`n"
    Write-FixtureFile $root 'scripts\Tool.ps1' "Write-Output 'ok'`n"
    Write-FixtureFile $root 'docs\SCRIPTS.md' "# Scripts`n| script | purpose | how to call | read-only or modifies | date |`n| --- | --- | --- | --- | --- |`n| ``scripts/Tool.ps1`` | Prints ok | ``.\scripts\Tool.ps1`` | Read-only | 2026-12-05 |`n"
    $index = "{`n  `"schema`": 1,`n  `"skills`": {`n    `"demo`": {`n      `"version`": 2,`n      `"whatsNew`": `"Second version.`"`n    }`n  }`n}`n"
    Write-FixtureFile $root 'skills-index.json' $index
    if (-not $NoGenerator) {
        # The real generator, so the checker's -Check call has something to run; it rewrites the index from the fixture's SKILL.md.
        [void](New-Item -ItemType Directory -Path (Join-Path $root 'scripts') -Force)
        [IO.File]::Copy($generatorSource, (Join-Path $root 'scripts\Update-SkillsIndex.ps1'))
        $sv = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'scripts\Update-SkillsIndex.ps1') -RepoRoot $root 2>&1 | Out-Null
        $ErrorActionPreference = $sv
    }
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & git -C $root init -q 2>$null | Out-Null
    & git -C $root config user.email 'test@example.invalid' | Out-Null
    & git -C $root config user.name 'Test' | Out-Null
    & git -C $root config core.autocrlf false | Out-Null
    & git -C $root add -A 2>$null | Out-Null
    & git -C $root commit -q -m 'fixture' 2>$null | Out-Null
    $ErrorActionPreference = $saved
    return $root
}

function Invoke-Checker([string]$Root, [switch]$RunTests, [switch]$RunRoutineTests) {
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $checker, '-Root', $Root, '-AsJson')
    if ($RunTests) { $arguments += '-RunTests' }
    if ($RunRoutineTests) { $arguments += '-RunRoutineTests' }
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell.exe @arguments 2>&1 | Out-String); $code = $LASTEXITCODE } finally { $ErrorActionPreference = $saved }
    $json = $out.Trim() | ConvertFrom-Json
    return [pscustomobject]@{ Code = $code; Fail = [int]$json.Fail; Warn = [int]$json.Warn; Passed = $json.Passed; Problems = @($json.Problems); SkippedTests = @($json.SkippedTests); Raw = $out }
}
function Has-Problem($Result, [string]$Level, [string]$Check) { return (@($Result.Problems | Where-Object { $_.Level -eq $Level -and $_.Check -eq $Check }).Count -gt 0) }

try {
    $fx = New-Fixture 'clean'
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 0 -and $r.Fail -eq 0 -and $r.Warn -eq 0) "A clean repo must pass without warnings: $($r.Raw)"

    $fx = New-Fixture 'lone-lf-new'
    [IO.File]::WriteAllText((Join-Path $fx 'docs\New.md'), "line one`nline two`n", (New-Object Text.UTF8Encoding($false)))
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'line-endings')) 'A new file with LF line endings must FAIL line-endings.'

    $fx = New-Fixture 'lone-lf-legacy'
    [IO.File]::WriteAllText((Join-Path $fx 'docs\NOTES.md'), "# Notes`nText.`n", (New-Object Text.UTF8Encoding($false)))
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; & git -C $fx add -A 2>$null | Out-Null; & git -C $fx commit -q -m 'legacy' 2>$null | Out-Null; $ErrorActionPreference = $saved
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 0 -and (Has-Problem $r 'WARN' 'line-endings') -and $r.Fail -eq 0) 'An unchanged committed file with LF must only WARN.'

    $fx = New-Fixture 'control'
    Write-FixtureFile $fx 'docs\Bad.md' ("Text " + [char]7 + " bell`n")
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'control-chars')) 'A bell character must FAIL control-chars.'

    $fx = New-Fixture 'parse'
    Write-FixtureFile $fx 'scripts\Broken.ps1' "function Oops {`n    Write-Output 'unclosed'`n"
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'parse')) 'A script that does not parse must FAIL parse.'

    $fx = New-Fixture 'no-changelog-entry'
    $path = Join-Path $fx 'demo\SKILL.md'; $text = [IO.File]::ReadAllText($path)
    [IO.File]::WriteAllText($path, $text.Replace('CURRENT_SKILL_VERSION = 2', 'CURRENT_SKILL_VERSION = 3'), (New-Object Text.UTF8Encoding($false)))
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'version')) 'A version without a changelog line must FAIL version.'

    $fx = New-Fixture 'changelog-ahead'
    $p2 = Join-Path $fx 'demo\SKILL.md'; $text = [IO.File]::ReadAllText($p2)
    [IO.File]::WriteAllText($p2, $text.Replace("  - v2 - Second version.", "  - v3 - Third.$crlf  - v2 - Second version."), (New-Object Text.UTF8Encoding($false)))
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'version')) 'A changelog entry newer than the version must FAIL version.'

    $fx = New-Fixture 'index-stale'
    $p3 = Join-Path $fx 'skills-index.json'
    [IO.File]::WriteAllText($p3, ([IO.File]::ReadAllText($p3)).Replace('"version": 2', '"version": 1'), (New-Object Text.UTF8Encoding($false)))
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'version') -and ($r.Raw -match 'Update-SkillsIndex')) 'A stale index must FAIL version and name the fix.'

    $fx = New-Fixture 'front-matter'
    $p4 = Join-Path $fx 'demo\SKILL.md'
    [IO.File]::WriteAllText($p4, ([IO.File]::ReadAllText($p4)).Replace('name: demo', 'name: other'), (New-Object Text.UTF8Encoding($false)))
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'front-matter')) 'A name that differs from the folder must FAIL front-matter.'

    $fx = New-Fixture 'scripts-index-columns'
    $p5 = Join-Path $fx 'docs\SCRIPTS.md'
    [IO.File]::AppendAllText($p5, "| ``scripts/Tool.ps1`` | only two columns |$crlf")
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'scripts-index')) 'A SCRIPTS.md row with two columns must FAIL scripts-index.'

    $fx = New-Fixture 'scripts-index-missing'
    [IO.File]::AppendAllText((Join-Path $fx 'docs\SCRIPTS.md'), "| ``scripts/Gone.ps1`` | p | c | Read-only | 2026-12-05 |$crlf")
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'scripts-index')) 'A SCRIPTS.md row for a missing file must FAIL scripts-index.'

    $fx = New-Fixture 'links'
    Write-FixtureFile $fx 'docs\Links.md' "A [broken](missing/file.md) link, a [web](https://example.invalid/x), an [anchor](#top), and in code: ``[x](nothing.md)```n"
    Write-FixtureFile $fx 'docs\Fence.md' "Before`n``````text`n[y](also-missing.md)`n```````nAfter`n"
    $r = Invoke-Checker $fx
    $linkFails = @($r.Problems | Where-Object { $_.Check -eq 'links' })
    Assert-True ($r.Code -eq 1 -and $linkFails.Count -eq 1 -and $linkFails[0].Message -match 'missing/file.md') "Only the real broken link must FAIL (web, anchor and code links ignored): $($r.Raw)"

    $fx = New-Fixture 'personal'
    Write-FixtureFile $fx 'docs\Personal.md' ('Path C:\Users\' + 'someone' + '\Documents' + "`n")
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'personal-data')) 'A per-user profile path must FAIL personal-data.'

    # The user name and the e-mail address come from the machine, so the test sets fake ones and restores the real ones.
    $realUser = $env:USERNAME
    $fakeUser = 'zzfakeuser' + [guid]::NewGuid().ToString('N').Substring(0, 4)
    $fakeMail = 'fake.person@corp.invalid'
    try {
        $fx = New-Fixture 'personal-runtime'
        $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; & git -C $fx config user.email $fakeMail | Out-Null; $ErrorActionPreference = $saved
        Write-FixtureFile $fx 'docs\Who.md' "Owner $fakeUser wrote this.`nContact $fakeMail.`n"
        $env:USERNAME = $fakeUser
        $r = Invoke-Checker $fx
        $pd = @($r.Problems | Where-Object { $_.Check -eq 'personal-data' })
        Assert-True ($r.Code -eq 1 -and @($pd | Where-Object { $_.Message -match 'user name' }).Count -eq 1 -and @($pd | Where-Object { $_.Message -match 'e-mail' }).Count -eq 1) "The runtime user name and the configured git e-mail must each FAIL personal-data: $($r.Raw)"
        $env:USERNAME = 'ab'
        Write-FixtureFile $fx 'docs\Who.md' "Short name ab is ignored, and so is test@example.invalid.`n"
        $r = Invoke-Checker $fx
        Assert-True ($r.Code -eq 0 -and $r.Fail -eq 0) "A user name under 4 characters and an example address must not FAIL: $($r.Raw)"
    } finally { $env:USERNAME = $realUser }

    $fx = New-Fixture 'placeholders-ok'
    Write-FixtureFile $fx 'docs\Ok.md' "Use %USERPROFILE%\.copilot and C:\Users\<user>\x and C:\Users\Public\y.`n"
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 0 -and $r.Fail -eq 0) "Placeholders and public profile paths must not FAIL: $($r.Raw)"

    # Fix 1: git collapses an untracked folder to one line unless asked for every file; a LF file inside it must still FAIL.
    $fx = New-Fixture 'untracked-folder'
    [void](New-Item -ItemType Directory -Path (Join-Path $fx 'newdir'))
    [IO.File]::WriteAllText((Join-Path $fx 'newdir\Sub.md'), "a`nb`n", (New-Object Text.UTF8Encoding($false)))
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'line-endings')) 'An LF file inside a new untracked folder must FAIL line-endings.'

    # Fix 2: a non-ASCII file name is read as it is (no quoted-name skip) and checked like any other file.
    $fx = New-Fixture 'unicode-name'
    [IO.File]::WriteAllText((Join-Path $fx ('docs\caf' + [char]0xE9 + '.md')), "a`nb`n", (New-Object Text.UTF8Encoding($false)))
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'line-endings') -and -not (Has-Problem $r 'WARN' 'files')) "A non-ASCII file name must be checked, not skipped: $($r.Raw)"

    # Fix 3: the generator's -Check runs, so reworded changelog text without a new version is caught.
    $fx = New-Fixture 'whatsnew-stale'
    $p6 = Join-Path $fx 'demo\SKILL.md'
    [IO.File]::WriteAllText($p6, ([IO.File]::ReadAllText($p6)).Replace('Second version.', 'Second version, reworded.'), (New-Object Text.UTF8Encoding($false)))
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (@($r.Problems | Where-Object { $_.Check -eq 'version' -and $_.Message -match 'out of date' }).Count -eq 1)) "A reworded changelog line without a version change must FAIL as out of date: $($r.Raw)"

    # The changelog may live in <skill>\references\changelog.md instead of SKILL.md; both tools must read it there.
    $fx = New-Fixture 'ref-changelog'
    $p7 = Join-Path $fx 'demo\SKILL.md'
    $skillText = [IO.File]::ReadAllText($p7)
    $moved = "- v2 - Second version.$crlf- v1 - First version.$crlf"
    $skillText = $skillText.Replace("  - v2 - Second version.$crlf  - v1 - First version.$crlf", '- Changelog: demo\references\changelog.md' + $crlf)
    [IO.File]::WriteAllText($p7, $skillText, (New-Object Text.UTF8Encoding($false)))
    Write-FixtureFile $fx 'demo\references\changelog.md' ("# demo changelog`n- v2 - Second version.`n- v1 - First version.`n")
    $sv = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $fx 'scripts\Update-SkillsIndex.ps1') -RepoRoot $fx 2>&1 | Out-Null
    $ErrorActionPreference = $sv
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 0 -and $r.Fail -eq 0) "A changelog kept in references\changelog.md must satisfy the version check and the index: $($r.Raw)"
    Assert-True (([IO.File]::ReadAllText((Join-Path $fx 'skills-index.json'))) -match 'Second version') 'The index generator must take whatsNew from references\changelog.md.'

    $fx = New-Fixture 'ref-changelog-missing'
    $p8 = Join-Path $fx 'demo\SKILL.md'
    $t8 = [IO.File]::ReadAllText($p8).Replace("  - v2 - Second version.$crlf  - v1 - First version.$crlf", '')
    [IO.File]::WriteAllText($p8, $t8, (New-Object Text.UTF8Encoding($false)))
    Write-FixtureFile $fx 'demo\references\changelog.md' "# demo changelog`n- v1 - First version.`n"
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'version')) 'A references\changelog.md without the current version must FAIL version.'

    $fx = New-Fixture 'offline-skips-live-navigation'
    Write-FixtureFile $fx 'scripts\agent\Test-Demo.ps1' "Write-Output 'offline passed'`n"
    Write-FixtureFile $fx 'scripts\agent\Test-UiMapNavigation.ps1' "throw 'The live navigation test must not run unattended.'`n"
    $r = Invoke-Checker $fx -RunTests
    Assert-True ($r.Code -eq 0 -and $r.Fail -eq 0 -and $r.Passed.tests -eq 1) "The offline runner must execute the ordinary suite and skip live navigation: $($r.Raw)"

    $fx = New-Fixture 'offline-failure-still-reported'
    Write-FixtureFile $fx 'scripts\agent\Test-Demo.ps1' "throw 'Expected offline failure.'`n"
    $r = Invoke-Checker $fx -RunTests
    Assert-True ($r.Code -eq 1 -and (Has-Problem $r 'FAIL' 'tests')) 'An ordinary offline test failure must still fail the checker.'

    $fx = New-Fixture 'offline-script-root-default'
    Write-FixtureFile $fx 'scripts\agent\Test-IdleChatRename.ps1' 'param([string]$SourcePath = (Join-Path $PSScriptRoot "fixture"))'
    $r = Invoke-Checker $fx -RunTests
    Assert-True ($r.Code -eq 0 -and $r.Fail -eq 0 -and $r.Passed.tests -eq 1) "A suite using a script-root parameter default must run through Command mode: $($r.Raw)"

    $fx = New-Fixture 'routine-skips-special-suites'
    Write-FixtureFile $fx 'scripts\agent\Test-Demo.ps1' "Write-Output 'routine passed'`n"
    Write-FixtureFile $fx 'scripts\agent\Test-CheckRepo.ps1' "throw 'The checker fixture suite must not run routinely.'`n"
    Write-FixtureFile $fx 'scripts\agent\Test-SkillUnbumpedWarning.ps1' "throw 'The version-warning fixture suite must not run routinely.'`n"
    Write-FixtureFile $fx 'scripts\agent\Test-UiMapNavigation.ps1' "throw 'The live navigation test must not run unattended.'`n"
    $r = Invoke-Checker $fx -RunRoutineTests
    Assert-True ($r.Code -eq 0 -and $r.Fail -eq 0 -and $r.Passed.tests -eq 1 -and ($r.SkippedTests -join ',') -eq 'Test-CheckRepo.ps1,Test-SkillUnbumpedWarning.ps1') "Routine mode must run ordinary tests and report both skipped infrastructure suites: $($r.Raw)"

    $fx = New-Fixture 'full-includes-special-suites'
    Write-FixtureFile $fx 'scripts\agent\Test-Demo.ps1' "Write-Output 'offline passed'`n"
    Write-FixtureFile $fx 'scripts\agent\Test-CheckRepo.ps1' "Write-Output 'checker fixture passed'`n"
    Write-FixtureFile $fx 'scripts\agent\Test-SkillUnbumpedWarning.ps1' "throw 'Expected special-suite failure.'`n"
    Write-FixtureFile $fx 'scripts\agent\Test-UiMapNavigation.ps1' "throw 'The live navigation test must not run unattended.'`n"
    $r = Invoke-Checker $fx -RunTests -RunRoutineTests
    Assert-True ($r.Code -eq 1 -and $r.Fail -eq 1 -and $r.Passed.tests -eq 2 -and $r.SkippedTests.Count -eq 0 -and @($r.Problems | Where-Object { $_.Check -eq 'tests' -and $_.Message -like 'Test-SkillUnbumpedWarning.ps1 exited 1*' }).Count -eq 1) "Full mode must take precedence, execute both infrastructure suites, report their failures and still exclude live navigation: $($r.Raw)"

    $fx = New-Fixture 'no-generator' -NoGenerator
    $r = Invoke-Checker $fx
    Assert-True ($r.Code -eq 0 -and $r.Fail -eq 0) "A repo without scripts\Update-SkillsIndex.ps1 must still pass the number check: $($r.Raw)"
}
finally {
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { if (Test-Path -LiteralPath $base) { Get-ChildItem -LiteralPath $base -Recurse -Force -File | ForEach-Object { $_.IsReadOnly = $false }; [IO.Directory]::Delete($base, $true) } } catch { }
    $ErrorActionPreference = $saved
}
Write-Host "PASS: $script:assertions assertions; a clean repo passes, and line endings (new file FAIL, legacy WARN), control characters, parse errors, version without changelog line, changelog ahead of version, stale index, front-matter name, SCRIPTS.md columns and missing file, broken links (code and web links ignored) and personal data (path, runtime user name, configured e-mail) are caught; untracked folders and non-ASCII names are checked; a reworded changelog line without a version change is caught; a changelog kept in references\changelog.md is read by the checker and the index generator; placeholders are accepted. Real repo untouched."
