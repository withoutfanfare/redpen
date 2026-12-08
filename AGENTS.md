# AGENTS.md

This file provides guidance to Codex (and other AI coding agents) when working with code in this repository.

## What this is

`redpen` — a single-file Bash CLI that gives automatic, background code review
for Claude Code. A Stop/SessionEnd hook captures a session's diff, a launchd
watcher reviews it (Claude or optionally Codex as the routine reviewer, plus a
deep Fable review on sensitive paths or risky code, then an Opus pass that
verifies each finding), and a Markdown report lands in the user's reviews
folder. The CLI has no build step: `redpen` at the repo
root is the shipped artefact. `redpen install` normally symlinks a persistent
checkout onto `PATH`, so edits can affect the installed CLI immediately;
`--copy` installs a standalone copy. The Swift menu-bar app lives separately
under `redpen-bar/` and requires a build.

## Commands

```bash
bash test/redpen-test.sh          # full CLI test suite, with model stubs
redpen-bar/bin/test               # Swift core, store and delivery tests
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --package-path redpen-bar -c release  # build the menu-bar executable (needs Xcode, not Command Line Tools)
./redpen test                     # end-to-end self-test of an installed instance
./redpen status                   # health check: watcher, hook, config, queue
./redpen tidy                     # archive old reviews, delete very old ones + spent plumbing
./redpen tidy --dry-run           # preview what tidy would move/delete
shellcheck redpen                 # if changing the script, check it still lints clean
```

Run the Bash suite and ShellCheck after changes to `redpen`. Run the Swift
suite and release build after app changes. `redpen-bar/bin/test` supplies the
Swift Testing framework paths for Command Line Tools installations. Build and
module caches must be writable; use temporary cache paths in restricted environments.

## Architecture

The CLI lives in one file, `redpen`, organised as a dispatch table in
`main()` at the bottom mapping subcommands to `cmd_*` functions. Reading order
to understand a change:

1. **`cmd_hook`** — runs as the Stop/SessionEnd hook. Skips protected
   branches (`REVIEW_PROTECTED_BRANCHES` / `redpen.protected-branches`) and
   detached HEADs, fetches `$BASE_BRANCH` from `origin`, then diffs the
   working tree against `git merge-base origin/$BASE_BRANCH HEAD` (not just
   HEAD, so uncommitted work at session end is included). There is no fallback
   to another branch, and a failed fetch records a capture error, because a wrong
   base gives a confident review of the wrong code. The job records the base
   as `ref@commit`. It appends untracked files via
   `git diff --no-index`, excludes generated/vendored/binary noise, dedupes
   against jobs queued in the last 24h by repository, branch, worktree, commit and patch content, and writes a job file
   (YAML frontmatter, no body) to `$QUEUE_DIR/inbox/`.
2. **`cmd_run`** — invoked by launchd (`QueueDirectories` watch on `inbox/`)
   whenever a job appears. Supervises up to `REVIEW_MAX_WORKERS` reviews
   (1–4, default 1). Each worker claims the oldest ready job whose checkout
   is free, checking the global limit under the queue lock. It parses frontmatter with
   a fixed key allowlist (no `eval`, since job files are semi-untrusted:
   anything with filesystem access can drop one in `inbox/`), confines
   `diff_file` to `$QUEUE_DIR/diffs` (rejects path traversal), runs a routine
   review (Codex if `REVIEW_USE_CODEX=true` and available, else Claude
   Opus 5.5, both at high effort, all from the shared `review_brief`), a deep
   Fable 5.2 review (always Claude, so a Codex routine pass gets a second model family) if `high_stakes: true` or `risky_diff_reason` finds risky code,
   and — only when more than one review ran (deep pass, or a diff split into
   parts by `split_review_diff`) — synthesises them into one ranked/deduped
   report via a low-effort Sonnet call (with one review, synthesis is skipped
   and the routine output *is* the report, so the model is never handed a
   single input it can't merge). When every review consists solely of the prescribed
   low-risk note, rollback, clean sentence and clean verdict, the runner keeps every distinct
   note pair verbatim. Identical notes need no merge call. A bounded Haiku call can
   select the lead pair, with original order as the fallback. A report with findings then goes through an
   Opus verification pass that drops findings the diff disproves; a verifier
   failure keeps the unverified report and says so. A failed required frontier pass goes to `failed/` with diagnostics.
   Failed or invalid synthesis preserves both reviewer outputs in an active
   report. Routine and synthesis outputs end with a `VERDICT: CLEAN`/`VERDICT:
   FINDINGS` line; `report_is_clean` reads it (a missing/malformed verdict
   defaults to not-clean). Findings also prevent a clean verdict. A clean report is born-archived to
   `$REPORT_DIR/implemented/` with `clean: true` and never posted to a PR;
   unresolved findings land in `$REPORT_DIR`. With posting enabled, `gh` can
   publish severity counts to the PR for the captured repository, branch and
   commit. The verdict line is stripped from the saved body.
   Models are configured per stage in `config.sh`; missing or empty model keys
   use the defaults in `resolve_config`. Deep review always runs on Claude.
3. **`cmd_install` / `cmd_uninstall`** — link or copy the script to
   `~/.local/bin/redpen`, write `~/RedPenReviewQueue/config.sh` from
   `emit_config_template`, write the security-auditor subagent from
   `emit_agent` to `~/.claude/agents/`, write and bootstrap the launchd plist
   from `emit_plist`, and register/unregister the hook in
   `~/.claude/settings.json` via inline Python (JSON-safe merge/strip, never
   a blind overwrite). `migrate_claude_ops` cleans up a predecessor tool's
   leftovers (old plist names, old hook symlink, old austerity toggle) so
   `install` doubles as an upgrade path.
4. **`cmd_status` / `cmd_health` / `cmd_capture` / `cmd_retry` /
   `cmd_dismiss` / `cmd_test` / `cmd_trigger` / `cmd_austerity` /
   `cmd_config`** — operational commands. `cmd_health --json` supplies the app
   with read-only setup and queue state. `redpen stats --json --days 7|30`
   supplies the Statistics window with queue timings and finding feedback.
   Retry and dismiss preserve failed-job
   evidence, while capture validates an explicit Git checkout. `cmd_test`
   plants a synthetic job
   end-to-end and refuses to run unless the real inbox is empty, so in practice
   it won't consume or corrupt a real job.
5. **`cmd_tidy`** — age-based housekeeping: unanswered reviews expire to
   `reviews/expired/` after 14 days; expired, implemented and superseded reviews
   delete after 30; and unreferenced spent plumbing (`done/`, `failed/`,
   `dismissed/`, `diffs/`) deletes after 7. Session baselines survive tidy
   because a host can resume a session without signalling its end. The sweep
   runs at most once a day via `maybe_tidy`, called from `cmd_run`. Archive
   retention uses both modification and change time so a move starts the clock.

**State lives outside the repo**, at `~/RedPenReviewQueue/` (config, queue
directories `inbox/processing/done/failed/diffs/logs`, metrics CSV) and the
user's reviews folder (`~/RedPenReviewQueue/reviews` by default). Nothing under those
paths is part of this repo.

**Everything the installer writes is generated from the script itself** —
`emit_config_template`, `emit_agent`, `emit_plist` are heredocs inside
`redpen`. To change the shipped config template, agent prompt, or plist,
edit the `emit_*` function, not a file elsewhere.

**Security-sensitive parsing**: job files in `inbox/` are treated as
untrusted — frontmatter is parsed with a Python allowlist (not `eval`), and
`diff_file` paths are canonicalized and checked against `$QUEUE_DIR/diffs`
before use. Preserve this pattern in any change that reads job files.

## Testing conventions (`test/redpen-test.sh`)

- Pure Bash, no framework. `assert_eq` / `assert_contains` / `assert_status`
  tally to files under a `mktemp -d` (not shell variables) because assertions
  often run inside `( ... )` subshells for environment isolation, and a
  subshell's variable changes don't propagate to the parent.
- Tests `source` the `redpen` script to call its internal functions directly
  (e.g. `resolve_config`, `emit_config_template`) rather than only shelling
  out to the CLI.
- `test/stubs/{claude,codex,gh}` are fake CLIs on `PATH` for
  `test_integration`, so the suite never calls real model backends.
- Add a new test function and call it in the invocation list at the bottom of
  the file (plain function calls, not a runner/registry).

## Conventions specific to this repo

- Bash only, `set -uo pipefail` (not `-e` — many functions rely on trapping
  non-zero exits themselves, e.g. `fail_job`).
- No new dependencies: the script must keep working with just `claude`,
  `python3`, `git`, and `timeout` (from GNU coreutils — not shipped with macOS,
  so it's assumed present on any box redpen runs on). A missing `codex`/`gh`
  degrades gracefully, it never hard-fails.
- Comments in the script explain *why*, especially around security-sensitive
  parsing and non-obvious shell gotchas (e.g. the `pipefail` + `grep -q` trap
  in `cmd_status`) — match that style, don't add narration of *what* the code
  does.
