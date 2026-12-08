# redpen

<p align="center">
  <img src="redpen-bar/Resources/AppIcon-1024.png" alt="RedPen app icon" width="144" height="144">
</p>

**Automatic code review for local coding agents.** After every coding session,
the code you changed is reviewed in the background, and a report lands in a
folder a minute later. You don't run anything.

Think of it as a senior engineer who reads over your shoulder after each
session and leaves notes, without you ever having to ask.

## What you get

- **Bugs and security issues caught before the PR**, while the change is still
  fresh in your head.
- **Zero effort.** It runs on its own when a session ends. Nothing to remember,
  nothing to type.
- **Reviews that look for what breaks in production.** Every reviewer works
  from one brief covering correctness, security, reliability, performance and
  production readiness, with traps specific to Laravel, Nuxt/Vue, Tauri, Swift,
  shell and Python. It sees each changed function in full plus the branch's
  commit messages, so it can tell when code does not do what it claims.
- **Sharper eyes on the risky stuff.** Changes touching auth, payments,
  routes, migrations or app config — or code that handles request input, raw
  SQL, shell commands, raw HTML, uploads or credentials anywhere — also get a
  deep second review from Fable. With Codex on, that puts two model families
  on every risky change, because they miss different bugs. Genuine secret files (`.env`, keys, credential stores) are withheld
  from every reviewer and only listed by name.
- **Reviewers see the diff and little else.** Each review runs in an empty
  folder with all tools, slash commands, sessions and browser access disabled;
  the only input is the captured diff plus the review prompt, so the reviewer
  cannot browse your repository or home directory. The one
  addition is a short `REVIEW.md` at the repository root, if you keep one:
  its first 4,000 bytes, read from the base branch so a branch cannot rewrite
  its own review rules. Say there what a failure looks like in this project.
- **Works across agents.** The installer registers whichever supported hosts it
  finds: Claude Code, Codex, Gemini CLI, Kimi CLI, Copilot CLI, and OpenCode.
- **Local, with a clear list of what leaves your machine.** Diffs and reports
  stay on your machine, and nothing is sent until a review runs. These requests
  go to the review models you configure: the diff and review prompt; then, for
  the checking step, the findings plus up to 12 tracked files from the reviewed
  commit that those findings name (size-capped; files with secret-looking names
  such as `.env` or keys are never sent, but a file with an ordinary name that
  holds a credential would be). Optional: `REVIEW_POST_TO_PR` posts only
  severity counts to an open pull request, and `REVIEW_POST_COMMAND` runs a
  command you choose after each report.
- **Fewer false alarms.** Before a report is filed, Opus checks every finding
  against the code and drops the ones the diff disproves (listed at the end so
  nothing vanishes silently). Findings you reject with `redpen feedback` are
  not raised again on later reviews of the same branch.
- **Reviews that converge.** Each review remembers the commit it saw and what
  it reported. The next review of the branch is told which files changed since,
  looks closest at those, and does not repeat what it already reported. Bugs in
  code the branch did not change go under a separate "Pre-existing" heading.
  Every report starts with a risk line and the step that would undo the change.
- **Cheap where it can be.** Routine review uses Opus 5.5 or Sol 6.2. Fable is
  reserved for sensitive or risky changes; merging stays on Sonnet.

## How it works

`session ends → hook captures the diff → queued → launchd watcher reviews it
in the background → report saved`

Routine review runs on Claude or, when selected, Codex, at high effort. Risky
changes also get a deep Fable review; very large diffs are reviewed in parts and
merged; any findings are then verified by Opus before the report is saved.
Reviews only happen when code actually changed, and the same diff is never
reviewed twice within 24 hours. Each report's `base:` line records exactly
what it was compared against, for example `base: origin/staging@6817d53a2`.

## Let your AI set it up

Setting up involves a few checks and settings. If you would rather not do them
by hand, ask your coding assistant (Claude Code, Codex or similar) to do it.
Paste this into a new session:

```text
Set up Red Pen on this Mac for me. Follow the instructions in docs/AI-SETUP.md
in the Red Pen repository, https://github.com/withoutfanfare/redpen. If you have
not cloned it yet, fetch that file from the repository first. Tell me what you
will change and wait for my yes before you start. Do the steps you can, and ask
me to do the ones you cannot, one at a time.
```

The assistant checks what you already have, asks four short questions, installs,
and proves it works with `redpen test`. It cannot sign you in to Claude Code,
approve the Codex hook, install Xcode or restart your open sessions, so it will
ask you for those. The instructions are in [docs/AI-SETUP.md](docs/AI-SETUP.md).

## Get started

`redpen` is a single Bash file. Clone this repo (or just download the `redpen`
file on its own), then:

```bash
./redpen install
```

Installed from a clone, the binary is symlinked at the repo, so `git pull`
alone ships code fixes — no reinstall needed (pass `--copy` if you'd rather
have a standalone copy). Keeping a second machine in step is one command:

```bash
redpen update
```

That finds the newest release tag, checks its signature against the keys you
pinned, lists the changes and asks before it fast-forwards the checkout and
re-runs install (add `--yes` to skip the question). It refuses a tag that is
unsigned or signed by another key. Hooks and the watcher refresh too — `git
pull` alone leaves those on the old wiring. See
[docs/RELEASING.md](docs/RELEASING.md) for how releases are signed, and
`redpen update --head` to follow the branch tip without a signature.

If you would rather freeze a version you have read, install with
`./redpen install --copy` and update by hand. Restart any open
coding-agent sessions so they pick up the hooks, then check it worked:

```bash
redpen test
```

See [docs/TEAM-SETUP.md](docs/TEAM-SETUP.md) for the full walkthrough, and
[docs/USAGE.md](docs/USAGE.md) for day-to-day commands and troubleshooting.

## Commands

| Command | What it does |
|---|---|
| `install [--no-launchd]` | Set it up (also upgrades an install made before Red Pen had its current name) |
| `update [--yes] [--head]` | Verify the newest signed release tag, show the changes, ask, then move the checkout to it and re-run install |
| `uninstall [--no-launchd\|--purge]` | Remove it; keeps past reports unless `--purge` |
| `status` | Health check and recent activity |
| `health --json` | Read-only machine-readable setup and queue health |
| `stats --json --days 7` | Local review statistics for the last 7 or 30 days, including queue wait, run time and feedback by project and review |
| `capture --project PATH [--now]` | Capture a checkout with an explicit result; `--now` bypasses cooldown |
| `retry JOB.md` | Validate and requeue a failed job while preserving diagnostics |
| `dismiss JOB.md` | Move failed evidence into retained history |
| `test` | Prove it works end to end |
| `austerity on\|off\|status` | Force subagents to Sonnet (cost control) |
| `trigger stop\|session-end` | When reviews fire (default: `stop`) |
| `consolidate --project <absolute-repo-path> [--dry-run]` | Merge overlapping unsent reviews for one project |
| `feedback REPORT.md valid\|invalid\|intentional\|noise "finding"` | Record what a finding turned out to be: a real defect, wrong, meant that way, or true but not worth acting on. Only `valid` findings can come back on later reviews; `feedback stats` shows hit and noise rates per reviewer |
| `eval [--bin PATH]` | Score real reviews against the planted-bug fixtures in `test/eval` (calls the real models); `--bin` compares another redpen |
| `eval add NAME --head REF [--base REF] [--repo DIR] --bug FILE:LINE[ REGEX]` | Turn a real change that let a bug through into a fixture, so the eval scores what the reviewer really missed |
| `eval history` | Show the score of every eval run, to see whether a model or prompt change helped |
| `tidy [--dry-run]` | Archive old reviews and clear spent files (runs daily on its own) |
| `config` | Open your settings file for editing |
| `version` / `help` | This — `version` also shows the commit, so two machines can be compared |

## Configuration

Machine-local settings live in `~/RedPenReviewQueue/config.sh`, created on install
and never committed to a repo:

| Setting | Default | What it controls |
|---|---|---|
| `REVIEW_QUEUE_DIR` | `~/RedPenReviewQueue` | Where jobs, diffs, and logs live |
| `REVIEW_REPORT_DIR` | `~/RedPenReviewQueue/reviews` | Where finished reports are written |
| `REVIEW_BASE_BRANCH` | `main` | Branch reviews diff against. RedPen fetches it from `origin` at capture time and compares with `origin/<branch>` (a repo with no `origin` uses its local branch). There is no fallback: if the branch is missing or the fetch fails, the capture is skipped (per-repo override: `git config redpen.base-branch <branch>`) |
| `REVIEW_PROTECTED_BRANCHES` | `staging main master` | Branches never reviewed themselves, as they only receive work already reviewed on its own branch; a detached HEAD is never reviewed either (per-repo override: `git config redpen.protected-branches "<branches>"`) |
| `REVIEW_USE_CODEX` | `false` | `true` selects Codex instead of Claude for routine review; the deep pass stays on Claude |
| `REVIEW_CLAUDE_MODEL` | `claude-opus-5-5` | Routine Claude review and contained fallback from Codex |
| `REVIEW_CODEX_MODEL` | `gpt-6.2-sol` | Routine Codex review |
| `REVIEW_CLAUDE_DEEP_MODEL` | `claude-fable-5-2` | Sensitive or risky Claude review |
| `REVIEW_VERIFY_MODEL` | `claude-opus-5-5` | Claude verification of findings |
| `REVIEW_SYNTHESIS_MODEL` | `claude-sonnet-5-5` | Claude synthesis and report consolidation |
| `REVIEW_CLEAN_NOTES_MODEL` | `haiku` | Choose which original risk and rollback note appears first when all reviews explicitly say low risk and clean. Set to `off` for full synthesis. An explicit synthesis model also opts out unless you set this option. |
| `REVIEW_EVAL_EVERY_DAYS` | `0` | Run `redpen eval` in the background every N days (real model calls); `0` is off |
| `REVIEW_TRIGGER` | `stop` | `stop` or `session-end` |
| `REVIEW_POST_COMMAND` | none | A shell command run after each filed report, for example to log it to a notes app. It gets `REDPEN_REPORT`, `REDPEN_REPO`, `REDPEN_BRANCH`, `REDPEN_CLEAN` and `REDPEN_FINDINGS_HIGH`, `_MEDIUM` and `_LOW` in its environment, never the diff or report text. It has 10 seconds and cannot fail a review |
| `REVIEW_COOLDOWN_MINS` | `30` | Minimum gap between reviews of the same repo, branch and worktree; `0` disables |
| `REVIEW_MAX_WORKERS` | `1` | Maximum simultaneous reviews, from 1 to 4. Separate checkouts can run together. Reviews of one checkout run in order. |
| `REVIEW_SETTLE_SECS` | `60` | After the first hook fire, wait this long so a burst of sessions ending together is reviewed once, in its finished state; `capture --now` skips it, `0` disables |
| `REVIEW_SECRET_PATTERNS` | `.env`, keys, credential files | Globs whose contents are withheld from every reviewer (listed as `withheld_files` in the report) |
| `REVIEW_HIGH_STAKES_PATTERNS` | auth, password, payment, migration, config, routes | Globs that mark a change high-stakes: the code stays in the diff and gets the deep frontier review (risky code in any file also triggers it) |
| `REVIEW_PART_BYTES` | `160000` | Diffs larger than this are reviewed in parts of about this size, each a whole number of files, then merged |
| `REVIEW_SKIP_PATHS` | none | Repos never reviewed at all: the hook exits quietly for anything under these paths, for example a notes folder. A Bash array: `REVIEW_SKIP_PATHS=("$HOME/notes")` |

The default model IDs are the ones current in December 2026. Newer ones are listed in [Anthropic's model catalogue](https://platform.claude.com/docs/en/models/overview) and [OpenAI's Codex model guide](https://learn.chatgpt.com/docs/models).
Missing or empty model settings use the defaults above, so existing installations
pick up new defaults with the updated CLI. Set a model ID to pin that stage:

```bash
REVIEW_CODEX_MODEL="gpt-6.2-sol"
REVIEW_CLAUDE_DEEP_MODEL="claude-fable-5-2"
```

Use `redpen config` to edit these settings. Future model upgrades only need new
defaults in `resolve_config`; the installer leaves model settings empty rather
than pinning every machine to an old release. Deep review always runs on
Claude. A routine Codex review that fails for any reason falls back to contained
Claude. Model access depends on your account. Reports record the configured
model IDs.

A change bigger than about 900 KB is still reviewed: binary files never count, and the largest files are left out and named at the top of the report.

Edit it directly, or run `redpen config` to open it in your editor. An older
`REVIEW_SENSITIVE_PATTERNS` list still works: its stock source-code globs count
as high-stakes and everything else in it is treated as secret. `redpen trigger`
is all-or-nothing — if any host's hook file cannot be updated, it restores every
hook file byte-for-byte, leaves `REVIEW_TRIGGER` unchanged and exits non-zero
with the reason. The two
folder settings are yours to place anywhere — point `REVIEW_QUEUE_DIR` and
`REVIEW_REPORT_DIR` at whatever paths suit you (they're created if missing), and
the [redpen-bar](redpen-bar/README.md) menu bar app reads the same config, so it
always follows wherever you send them.

## Where reports land

Finished reports are written to `REVIEW_REPORT_DIR` (default `~/RedPenReviewQueue/reviews`),
one Markdown file per reviewed session.

Captures made during a target's cooldown retain the newest snapshot in
`deferred/`. The watcher checks deferred work every five minutes and queues it
when eligible. Existing installations must run `redpen install` again to
refresh the launchd plist with this periodic wake-up. Newly queued jobs still
trigger an immediate run; the five-minute interval reduces idle polling.
A successful empty capture clears that target's obsolete deferred snapshot;
capture failures keep the last valid snapshot and return a failure only for an
explicit capture.

Interrupted captures retain a request for watcher recovery. Recovery allows up
to 60 seconds per capture while existing inbox reviews proceed independently.
Requests for replaced checkouts move to `capture-requests/invalid/`; capture the
intended checkout again. Invalid retry journals are preserved in
`.retry-transactions/invalid/` with a diagnostic, so unrelated queue work can
continue. Storage and permission failures retain the journal for recovery.

If one branch accumulates overlapping reports, consolidate them manually:

```bash
redpen consolidate --project /absolute/path/to/repo --dry-run
redpen consolidate --project /absolute/path/to/repo
```

Waiting reports with a dispatch record, a disputed high-severity finding or a
failed verifier are excluded so their original evidence stays available. RedPen groups
them by the exact repository, branch, worktree and base (a report with no
recorded base is never merged), claims the source reports
into a private transaction folder (`reviews/.consolidating/`) so nothing can
swap them mid-merge, then asks the configured synthesis model to merge same-root-cause findings while
retaining unique findings and disagreements. A failed merge puts the original
reports back exactly as they were; if something else has taken an original's
name meanwhile, both files are kept and the collision is reported. On success,
the consolidated report replaces them in the main list; its sources remain in
`reviews/superseded/` until `redpen tidy` deletes them after 30 days. An
interrupted run is finished or undone by the next `consolidate` or `tidy`.

Consolidation also runs automatically after each review that lands in the
waiting list, for that review's project, so one branch does not stack up
overlapping reports. In the menu bar app, an eligible project's ⋯ menu offers
**Consolidate Reviews** for running it by hand.

For a menu bar app that surfaces these reviews at a glance — grouped by project,
with a count badge and a notification when a new one lands — see
[redpen-bar](redpen-bar/README.md).

## Requirements

- **macOS** (the background trigger uses `launchd`).
- **Claude Code**, logged in, with access to the configured Claude models (Opus 5.5,
  Fable 5.2 and Sonnet 5.5 by default).
- **git**, **python3** and GNU **`timeout`** (`brew install coreutils`). `redpen install` checks for all of them.
- **Optional capture hosts:** Codex, Gemini CLI, Kimi CLI, Copilot CLI, and
  OpenCode. RedPen registers the ones installed when `redpen install` runs.
- **Optional review backend:** the OpenAI Codex CLI.
- **Optional menu bar app:** [redpen-bar](redpen-bar/README.md) needs a full
  Xcode (not just the Command Line Tools) to build, and a code-signing
  identity, such as a free Apple Development certificate. Set
  `REDPEN_SIGNING_IDENTITY` to choose one. The `redpen` script works fine
  without the app.

## Licence

MIT. See [LICENSE](LICENSE). Copyright 2026 Stuntrocket.

Red Pen is an independent project. It is not affiliated with, endorsed by or
sponsored by Anthropic or OpenAI. Claude, Claude Code, Codex and the other
product names here belong to their owners and are used only to say what Red Pen
works with.
