---
name: install-skills
description: 'Install or update the Copilot skills in the Visual-Studio-Copilot-Skills repo on this machine by running the repo''s Install-Skills.ps1: clone or pull the repo, check what is new or outdated, install or update every skill into %USERPROFILE%\.copilot\skills\, optionally remove files no longer in the repo, and clone, update and build the companion toolkits (GraphTools, AgentDebugToolkit, VsChatHistoryToolkit) under %USERPROFILE%\.copilot\toolkits\. Use for: "install skills from <repo url>", "check the repo and update all the skills", "are my skills up to date", "update my skills". Never commits or pushes.'
---

# Install or update skills from the repo

## Skill Version

**CURRENT_SKILL_VERSION = 1**

Changelog:

- v1 - Defaults new skills checkouts to the per-user toolkit folder. Reuses valid recorded checkouts and gives actionable setup guidance, with permission before cloning, updating, building or installing.

All commands are PowerShell. Never write outside the repo clone, `%USERPROFILE%\.copilot\skills\`,
`%USERPROFILE%\.copilot\toolkits\` and `%USERPROFILE%\.copilot\skills-source.json`. Never commit or push.

## Setup permission and recovery

Never leave the person with only "missing", "not installed" or "update required". Name the affected
component, its expected per-user location, and what cannot work until it is ready. Explain the
proposed actions (source/toolkit clone or fast-forward, toolkit build, skill copy), Git/.NET
requirements and whether a new chat/VS restart might be needed. Ask: **"Install/update these
components now?"** before any clone, pull, build or installed-skill change. One explicit yes covers
only the stated setup scope; pruning or unrelated components require separate permission.

If declined, show runnable PowerShell commands for the selected URL and verified destination,
explain the unavailable functionality, and offer the documented source-only/read-only fallback
where one exists. Do not retry or install anyway. A check-only request stays read-only unless the
person subsequently approves setup. After approved setup, verify its statuses and resume the
original task only when its dependencies are ready; never announce success for a partial failure.

On a clean first setup where the default destination was checked and does not exist, the manual
commands are:

```powershell
$source = Join-Path $env:USERPROFILE '.copilot\toolkits\Visual-Studio-Copilot-Skills'
git clone 'https://github.com/citsuresh/Visual-Studio-Copilot-Skills.git' $source
if ($LASTEXITCODE -ne 0) { throw 'Skills clone failed; installation was not attempted.' }
& (Join-Path $source 'Install-Skills.ps1') -Remote -Force
```

For an existing verified checkout, give only its installer command, not another clone command.
Use the supplied URL/destination when customized; never run the clean-first-setup example over a
conflicting folder. If this skill/helper is not installed yet, the same guarded first-setup path
can bootstrap it after approval; lack of a helper must not become a circular setup dead end.

## 1. Locate or clone the repo

- Run this skill's `scripts\Resolve-SkillsSource.ps1` first (without `-Clone`, it is read-only).
  It returns `State`, `SourcePath`, `RecordState`, `Created` and `Detail`. Confirm the helper exists;
  if the updated helper is missing, report that the skill needs updating instead of inventing a path.
- With no supplied URL or location, prefer a valid checkout recorded in the current user's local
  `%USERPROFILE%\.copilot\skills-source.json`; preserve its origin, including an existing fork.
  Otherwise default to `https://github.com/citsuresh/Visual-Studio-Copilot-Skills.git`, checked out at
  `$env:USERPROFILE\.copilot\toolkits\Visual-Studio-Copilot-Skills`. Do not ask for a destination
  merely because no checkout is recorded. Never copy another machine's source record.
- Pass a supplied repository URL as `-RepoUrl`, or an explicitly chosen absolute destination as
  `-ClonePath`. Existing checkouts must be Git roots with an installer; supplied URLs must match
  their origin. The default destination must match the official source when no valid record exists.
  A different origin, non-repository folder or malformed record is a conflict: report it and ask,
  never overwrite, delete, relocate, stash or reset the person's files to make it work.
- A missing recorded directory is reported as `RecordState = Stale` and selects the default path.
  Explain that the old location is unavailable. If `State = NotCloned`, give the setup explanation
  above and ask permission; only after approval rerun the helper with `-Clone` and the same supplied
  options. The default location and official URL need no additional choice; a custom destination
  is used only when explicitly chosen. Ordinary Git clone uses the remote's default branch.
  Clone failure stops setup with a clear error and next action; never attempt installation then.
- A check-only request never passes `-Clone`: report `NotCloned`, its proposed destination and the
  applicable manual commands, offer installation, and stop unless setup is subsequently approved.
  Do not create folders, a source record or a checkout just to check.
- Set `<folder>` to the returned `SourcePath`. For an existing checkout, do not pull by hand:
  `Install-Skills.ps1 -Remote` (steps 2 and 3) fetches and fast-forwards safely. Do not move a valid
  developer checkout into the default folder; the installer records its actual path locally.
- Companion tools remain under `%USERPROFILE%\.copilot\toolkits\<toolkit>`; installed skills stay
  under `%USERPROFILE%\.copilot\skills\`. Cloning source alone does not install or enable a skill.

## 2. Check first (read-only)

Run `<folder>\Install-Skills.ps1 -Check -Remote` and read its output. The `REMOTE:` line says whether
GitHub has commits the clone does not (`UpToDate`, `Behind N commit(s)`, `Diverged`, `Unreachable`, ...),
with the commit subjects and the skills they touch. The last line is `RESULT: UpToDate` or
`RESULT: UpdatesAvailable (...)`. Each toolkit has a `TOOLKIT: <Name> <Status> (...)` line
(`UpToDate`, `NotInstalled`, `NeedsBuild`, `Behind`, `Diverged`, `NotAClone`, `NoDotnetSdk`, `NoGit`).
Summarise: what is new on GitHub, which skills are new or changed, installed files that are no longer
in the repo, and every toolkit that is not `UpToDate`.

- `REMOTE: Unreachable`: say GitHub could not be checked and that the result covers the local clone only.
- `REMOTE:` ending in `NOT pulled: uncommitted changes to tracked files` or `Diverged`: the clone cannot
  be updated automatically; report it and let the user decide.
- A request that only asks to check ("are my skills up to date", "check the repo") stops here.
- `UpToDate` with a reachable remote: say so and stop.

## 3. Install or update

Summarise the check and ask the setup-permission question before running
`<folder>\Install-Skills.ps1 -Remote -Force`, unless an earlier explicit yes already covered this
same installation scope. A first install builds three toolkits and takes about a minute; it needs
Git and a .NET SDK 8 or later. A toolkit with uncommitted changes, local commits or no git history
is left alone and reported. If the pull changed `Install-Skills.ps1` itself, the script runs the
new copy. `-SkipToolkits` leaves the toolkits out; explain which capabilities stay unavailable.

- If the check listed installed files that are no longer in the repo, ask the user once whether to
  remove them. Only if they agree, run `<folder>\Install-Skills.ps1 -Force -Prune`. Never add
  `-Prune` on your own.
- If the script fails, report the full error and stop; do not retry automatically.

## 4. Report

Say which skills were installed or updated, then run `Install-Skills.ps1 -Check` once more and quote
its `RESULT:` line as proof. Tell the user that new or updated skills may only appear in a new chat
session (restart Visual Studio if they still do not show).

Toolkit statuses that are not `UpToDate` after the run (`NoDotnetSdk`, `NotAClone`, `Diverged`, `CloneFailed`,
`PullFailed`, `BuildFailed`, ...): quote the `TOOLKIT:` line and say what it needs. The skills that use that
toolkit will not work until it is `UpToDate`.
