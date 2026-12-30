# Combined UI steps: design (draft, 2026-12-30)

Status: proposal. Nothing is built.

## The problem

One read-only task on the Claude window took about 34 s as six separate steps: 18.6 s between steps, mostly
the model, and 15.8 s running commands, of which the toolkit was about 6 s. The same reads as one command took
3.6 s of command time (2.34 s inside the script), not counting writing it. One run each; rough.

## What this means

Most of the gain comes from fewer model turns. An agent can have that today by putting several toolkit calls in
one script, with no toolkit change. A `batch` command would additionally save the start-up of one process per
step: about 150 ms each, from the 2026-12-28 POC on a small window, so roughly 1 s for six steps. That is an
estimate, not a measurement.

## Step 1 (recommended now): skill guidance only

Add to `ui-interaction/SKILL.md`:

- When the reads are already known (from `ui-map` or an earlier look), run them in one command and print every
  result with a label.
- Stop at the first failed call and report which one.
- Read once and filter in the script (one `inspect` with `--controlType` and enough `--maxDepth`), in place of
  one search per element.
- Read-only calls only. Input keeps the existing guarded lifecycle, one checked step at a time.

Needs a new skill version and changelog entry. No new code.

## Step 2 (only if a measurement justifies it): `batch` in agentdebug-ui

`batch --file <path|-> [--timeoutMs <n>]`

Input: each step is the argument list of an existing verb, so there is one parser and one set of checks.

    { "steps": [
      { "id": "window", "args": ["find-first", "--hwnd", "1234", "--strategy", "Name", "--value", "Send"] },
      { "id": "buttons", "args": ["inspect", "--hwnd", "1234", "--controlType", "Button", "--maxDepth", "35"] }
    ] }

Output: one JSON object with `success`, `stepsRun` and, per step, `id`, `exitCode`, `durationMs` and `result`
(the verb's own JSON, unchanged).

Rules:

- **Read-only verbs only** in version 1: `list-windows`, `inspect`, `find-first`, `find-all`, `get-text`,
  `get-state`, `get-cursor-pos`, `read-visible-text`, `wait-for-element`, `wait-for-window-change`,
  `wait-for-process-responding`, `delay`. Each must be confirmed read-only in code before it is listed.
- **No screenshots:** `inspect --screenshot` is refused, because it writes window content to disk.
- **A miss is not a failure:** `find-first` returns `found: false` and `find-all` returns no elements with success,
  so the batch carries on and the caller reads each result.
- **Check everything first.** A bad or disallowed step is `invalid-argument` and nothing runs.
- **Stop at the first failing step** (`batch-step-failed`, with its index). Later steps are not run.
- **Limits:** at most 20 steps and one overall time limit.
- **No values passed between steps** in version 1. The window handle is known before the batch.
- **Capability** `ui.batch.readonly.v1`; a caller checks it before use.
- **No MCP tool** in version 1 (the roadmap keeps skill plus CLI for token cost).

Implementation notes: each verb writes its JSON to the console, so `batch` redirects the console per step and
parses with the toolkit's depth limit (1000). A search on 2026-12-30 (toolkit fd1fad5) found no direct
standard-output writes in the UI CLI's sources, so verb output goes through the shared JSON writer.

Tests: a disallowed verb runs nothing; a failing middle step stops the rest; each result equals the same verb
run alone; a deep tree survives.

## Why input steps are left out

The courtesy rules check for the person's keyboard and mouse use between input steps, in the calling script.
Inside one process those checks would disappear, so a batch could keep typing while the person types. Input in a
batch would need the same check built into the toolkit, plus per-step verification. That is a separate design.

## Decision and measurement

1. Do step 1.
2. Time the same task with a script against a prototype `batch`, interleaved, at least 4 pairs, median.
3. Build step 2 only if the difference matters (suggested bar: 1 s or more per task).
