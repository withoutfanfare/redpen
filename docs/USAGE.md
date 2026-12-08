# Automatic Code Review: Everyday Guide

How to configure and use `redpen` once it's installed. For first-time setup
see `TEAM-SETUP.md`.

**The short version:** it runs itself. You finish a session in a supported coding
agent, the code you changed gets reviewed in the background, and a report appears
in your reviews folder a minute or so later. You never invoke it, and there's
nothing to start or remember. Most days, you just read the reports and use the
odd command below.

## How the pipeline works

1. A completion hook captures the diff of what changed during the session and
   drops a job in `~/RedPenReviewQueue/inbox/`. `redpen install` registers Claude
   Code, Codex, Gemini CLI, Kimi CLI, Copilot CLI, and OpenCode when found.
2. A **launchd watcher** notices queued work within about a second, checks the
   job and its
   diff (the diff must be a real file inside the queue's `diffs/` folder and
   match the hash the hook recorded — otherwise the job fails before any model
   runs), and reviews it (Claude, or Codex if you enabled it). Changes touching
   security-sensitive source, adding risky code, or removing authorisation or
   validation checks also get a deep review. The results are
   merged into one report. Any findings are then checked by Opus against the
   code, and ones the diff disproves are moved to a "Dropped by verification"
   list at the end. If that check drops a Critical or High finding, the report
   stays in your waiting list even when nothing else remains, so one checker
   never quietly overrules the reviewers on a serious finding.
3. The report lands in your reviews folder. A clean report, or one whose only
   findings are Low, goes straight into `implemented/` as history. A partial
   security review stays in the waiting list, including any completed findings.
4. With `REVIEW_POST_TO_PR=true`, a completed review with Medium or higher
   findings can post severity counts to an open GitHub pull request. RedPen
   checks the captured repository, branch and committed head before posting
   the counts against that commit. The report text and filenames stay local.
   Jobs with uncommitted changes or missing capture metadata stay local too.

Capture always covers the worktree root, including when the session starts in
a subdirectory. Duplicate detection and cooldown are scoped to the repository,
branch and worktree, so identical patches in separate checkouts each get a review.
A fresh capture first waits `REVIEW_SETTLE_SECS` (60 seconds by default) in
`deferred/`, so a burst of hook fires while files are still changing becomes one
review. If a changed snapshot arrives during cooldown, RedPen retains the newest one in
`deferred/`. The watcher checks deferred captures every five minutes and queues
them when eligible. Run `redpen install` after updating an existing installation
so its launchd plist gains this periodic wake-up. Newly queued jobs still trigger
an immediate run; the five-minute interval reduces idle polling.

An explicit capture prints its own outcome. A capture error prints the reason
and returns non-zero. Registered agent hooks remain silent and fail open, so a
capture fault cannot interrupt the host session. A successfully constructed
empty capture clears only that checkout's obsolete deferred snapshot. Git,
snapshot, size or publication failures preserve the last valid deferred state.

Capture requests are retained before Git discovery. If another capture or queue
operation is busy, the existing watcher retries the request on its next periodic
wake-up. An explicit capture reports **Pending** in this case. Captures for the
same checkout run one at a time; snapshot construction
does not hold the shared queue lock. Recovery captures the checkout's current
state and rejects requests whose recorded checkout has been replaced. Promotion
starts a fresh cooldown window. Only an explicit `capture --now` bypasses it.
Replay attempts have a short time budget so a hung Git process cannot starve
already queued reviews. Requests expire after seven days. An expired request
or a replaced checkout leaves a diagnostic and can be captured again.
Paths containing control characters are rejected because they cannot be recorded
faithfully in the job's line-based metadata.

If the required Opus pass fails, the job appears under **Failed** with its
diagnostics; it cannot become a clean report. If synthesis fails or returns an
invalid verdict, both completed reviewer outputs are preserved in an active
report for you to assess, even when the routine reviewer found nothing.
Retry records a durable transaction before moving the failed job into history.
The next queue operation completes interrupted retries before claiming work,
preserving the original descriptor and diagnostics without queuing a duplicate.

Every reviewer runs from an empty folder with all tools, slash commands, session
persistence and browser access disabled (`--safe-mode --tools ""` for Claude;
the equivalent read-only, tool-free, ephemeral flags for Codex). Its only input
is the review prompt plus a private copy of the verified diff, so nothing in
the repository or your home folder is reachable from the model. If the
installed Codex cannot honour those containment flags, redpen logs why and
runs the routine pass on the tool-free Claude reviewer instead — it never
quietly runs a less-contained Codex review.

Two kinds of path get special treatment (both configurable, see below):

- **Secret-bearing files** (`.env` and variants, private keys, credential and
  secret stores) are **withheld from every reviewer**. Their contents never
  enter the diff; the report just lists them under `withheld_files`.
- **Security-sensitive source** (auth, passwords, payments, routes, migrations,
  app config) **stays in the diff** and marks the job `high_stakes`, which is
  what triggers the deeper Opus pass — the security reviewer can only inspect
  code it is actually shown.

Reviews only happen when a non-excluded file actually changed. Chat-only sessions
produce nothing, and the same diff is never reviewed twice within 24 hours. The
working directory must be a Git repository and the diff must stay below the
900 KB input limit. A SessionStart baseline also preserves commits made directly
on the configured base branch.

## Commands

| Command | What it does |
|---|---|
| `redpen status` | Health check: watcher loaded, hook registered, config summary, queue counts, recent reports |
| `redpen health --json` | Read-only machine-readable setup and queue health |
| `redpen stats --json --days 7` | Show the current queue and review statistics over the last 7 or 30 days |
| `redpen capture --project PATH [--now]` | Captures an existing Git checkout and reports Queued, Deferred, Pending, Already covered, No changes or Skipped; `--now` bypasses cooldown without bypassing validation, withholding or size limits |
| `redpen retry JOB.md` | Validates the failed job and diff, preserves diagnostics in `dismissed/`, then queues a fresh copy |
| `redpen dismiss JOB.md` | Moves a failed job into `dismissed/` while preserving evidence |
| `redpen test` | End-to-end self-test: plants a synthetic job and confirms a report comes out |
| `redpen trigger stop\|session-end` | Switches whether reviews fire on Stop or on SessionEnd. All-or-nothing: if any host's hook file cannot be updated it restores every hook file, leaves the config unchanged and exits non-zero with the reason |
| `redpen austerity on\|off\|status` | Forces all subagents to Sonnet, for cost control |
| `redpen consolidate --project <absolute-repo-path> [--dry-run]` | Merges overlapping unsent waiting reviews for one project; `--dry-run` previews the groups |
| `redpen tidy [--dry-run]` | Archives old reviews and clears spent files; `--dry-run` previews without changing anything. Never overwrites a same-named archived report (it picks `name.1.md`, `name.2.md`…), counts only operations that succeeded, and exits non-zero if anything was left behind |
| `redpen config` | Opens `~/RedPenReviewQueue/config.sh` in your editor |
| `redpen install [--no-launchd] [--copy]` | (Re-)installs. From a git checkout it symlinks the binary at the repo, so code fixes ship live without reinstalling; `--copy` forces a standalone copy instead |
| `redpen uninstall [--no-launchd\|--purge]` | Removes redpen; `--purge` also deletes `~/RedPenReviewQueue` |
| `redpen update` | Verifies the newest signed `v*` release tag against your pinned keys, lists the incoming commits, asks (or takes `--yes`), fast-forwards the checkout the install points at (`--head` follows the branch tip unsigned), then re-runs install so hooks, config and the watcher refresh too. Only works when installed from a clone |
| `redpen version` / `redpen help` | Version and command summary. In a checkout `version` appends the short commit (`redpen 0.2.0 (93fa668)`) — comparing that across machines is the quickest way to spot drift |

## Reading a report

Each report opens with a small metadata block (machine, repo, branch, date),
then the findings. When two reviewers ran, the findings are merged,
de-duplicated, ranked by severity, and tagged with who found each one, e.g.
`[claude]`, `[opus]`, or `[both]`. Where the two disagreed, both views are
shown rather than one being silently picked.

When a review finds nothing actionable, it is filed straight into
`reviews/implemented/` (not the main list) so a clean pass never becomes noise
you have to dismiss by hand.

## Consolidating overlapping reviews

Consolidation runs automatically after each review that lands in the waiting
list, for that project. Run it by hand when you want to see or force the
grouping. Preview exactly what would be grouped, then run it without
`--dry-run`:

```bash
redpen consolidate --project /absolute/path/to/repo --dry-run
redpen consolidate --project /absolute/path/to/repo
```

The project path must be absolute and must exactly match the report's `repo`
metadata. Within that project, RedPen only selects reports in the waiting list
that have not been handed off. It creates a separate group for each exact
`repo + branch + worktree + repository identity + captured commit` combination,
so separate checkouts and capture identities never cross. Legacy reports group
separately from captures carrying identity. At least two eligible reports are
required in a group.

Sonnet performs a semantic merge. It combines findings only when they clearly
share a root cause. It preserves unique findings and disagreements, keeps the
highest supported severity, and records the source report names.

Before the model runs, the eligible source reports are **claimed**: moved out
of the waiting list into a private transaction folder
(`reviews/.consolidating/<transaction>/`) with a durable manifest recording each
file's identity and hash. The synthesis input, the archive move and any rollback
all work on those claimed files, so a report replaced under a concurrent writer
can never be merged or archived as if it were validated. While a consolidation
is running, its sources are briefly absent from the menu bar's waiting list.

The operation fails open: a model or output-validation failure publishes
nothing and puts every claimed report back under its original name. If some
other file has taken that name in the meantime it is left alone, the claimed
original is kept alongside it as `<name>.recovered.<transaction>`, and the
collision is printed. If a run is interrupted (crash, power loss), the next
`redpen consolidate` — even a `--dry-run` — or the next `redpen tidy` replays
the manifest under the same lock: an unfinished claim is restored, a
published-but-unarchived one is finished. A manifest it cannot read is reported
and left in place rather than guessed at.

After success, one consolidated report appears in the waiting list and the
source reports move to `reviews/superseded/`. They remain available for audit
until `redpen tidy` deletes them after 30 days.

Keep this manual for now, preferably using `--dry-run` first. RedPen does not
automatically run semantic consolidation. The menu bar app's always-visible
footer **Consolidate** menu lists only eligible projects. It runs only after
you deliberately select a project; the per-project action remains.

## Where everything lives

| Path | What it is |
|---|---|
| Your **reviews folder** | Finished reports. Wherever `REVIEW_REPORT_DIR` points (default `~/RedPenReviewQueue/reviews/`) |
| `…/reviews/implemented` | Clean and low-only reviews, and reports you archived. Deleted 30 days after archiving |
| `…/reviews/expired` | Unanswered reports moved out of the active list after 14 days. Deleted 30 days after expiry |
| `…/reviews/superseded` | Source reports retained after consolidation. Deleted 30 days after consolidation |
| `~/RedPenReviewQueue/inbox` / `deferred` | Jobs ready to run, and newest snapshots waiting for cooldown |
| `~/RedPenReviewQueue/done` / `failed` / `dismissed` | Processed jobs, retryable failures, and preserved dismissed or retried evidence |
| `~/RedPenReviewQueue/diffs` | Captured diffs (the exact code as it was at review time) |
| `~/RedPenReviewQueue/logs` | `dispatcher-stdout.log` / `dispatcher-stderr.log` (launchd), and `review-metrics.csv` |
| `~/RedPenReviewQueue/config.sh` | Your settings |
| `~/.claude/settings.local.json` | Holds austerity state (absent means off) |

## Housekeeping — when reviews get cleared

The reviews folder tidies itself so it never piles up. A daily sweep (it
piggybacks on the next review, so it only runs when redpen is active):

- **Reviews of a finished branch** — one deleted, or merged into its base and
  no longer checked out in any worktree — move into `reviews/expired/` at the
  next tidy.
- **Reviews** you haven't touched **expire after 14 days** into
  `reviews/expired/`, then **delete 30 days after that** — so a review
  lives about six weeks at most. Archiving one yourself into `implemented/`
  (the menu bar's
  **Archive** button) starts that 30-day clock straight away.
- **Superseded consolidation sources** in `reviews/superseded/` are **deleted
  after 30 days**.
- **Spent internal files** in `done/`, `failed/`, `dismissed/` and `diffs/`
  are eligible for deletion after 7 days. Tidy preserves inputs and diagnostics
  still needed by queued or retryable work. It also keeps session baselines so
  a session resumed after a long break retains its original starting commit.

Run it by hand any time with `redpen tidy`, or preview first with
`redpen tidy --dry-run` (shows what it would move or delete, changes nothing).
`redpen status` shows when it last ran.

## Configuration

All the knobs live in one file, `~/RedPenReviewQueue/config.sh` (edit directly, or
run `redpen config`):

| Setting | Default | What it does |
|---|---|---|
| `REVIEW_BASE_BRANCH` | `main` | Review covers what changed on your branch vs this branch |
| `REVIEW_REPORT_DIR` | `~/RedPenReviewQueue/reviews` | Where reports are written |
| `REVIEW_USE_CODEX` | `false` | `true` runs routine review on OpenAI Codex instead of Claude |
| `REVIEW_TRIGGER` | `stop` | `stop` or `session-end`: when reviews fire |
| `REVIEW_COOLDOWN_MINS` | `30` | Minimum gap between reviews of the same repo, branch and worktree; `0` disables |
| `REVIEW_SETTLE_SECS` | `60` | After the first hook fire, wait this long before reviewing, so several sessions ending together produce one review of the finished work. Counted from the first fire, so a busy session cannot put it off; `capture --now` skips it, `0` disables |
| `REVIEW_PART_BYTES` | `160000` | Diffs larger than this are reviewed in parts of about this size (each a whole number of files), then merged into one report. Lower it if big reviews feel shallow; raise it to save calls |
| `REVIEW_SECRET_PATTERNS` | `.env`, `.env.*`, `*.pem`, `*.key`, credential/secret stores | Changed files matching these are **withheld** from every reviewer; the report only lists their names |
| `REVIEW_HIGH_STAKES_PATTERNS` | `*auth*`, `*password*`, `*payment*`, `*migration*`, `config/*`, `routes/*` | Changed files matching these mark the job **high-stakes**: their code stays in the diff and gets the deep Opus review |
| `REVIEW_POST_COMMAND` | none | A shell command run after each filed report. It gets `REDPEN_REPORT`, `REDPEN_REPO`, `REDPEN_BRANCH`, `REDPEN_CLEAN`, `REDPEN_FINDINGS_HIGH`, `REDPEN_FINDINGS_MEDIUM` and `REDPEN_FINDINGS_LOW` in its environment, never diff or report text. It has 10 seconds and cannot fail a review |
| `REVIEW_SKIP_PATHS` | none | Whole repos that are **never reviewed**: the hook exits quietly for any worktree under these paths. Useful for notes folders, which churn constantly and hold no code. A Bash array, for example `REVIEW_SKIP_PATHS=("$HOME/notes")` |

**High-stakes paths is the setting you'll touch most.** It decides what counts
as "high-stakes" and earns the (more expensive) second Opus opinion. Add globs
that match the risky areas of *your* codebase: auth, payments, migrations,
anything handling money or user input. Keep the list tight, because every match
roughly doubles the cost of reviewing that change. Secret patterns are the
opposite: anything matching them is kept away from the model entirely, so keep
that list to files that genuinely hold credentials. An existing
`REVIEW_SENSITIVE_PATTERNS` list from an older install still works — its stock
source-code globs (`*auth*`, `*password*`, `*payment*`, `*migration*`,
`config/*`, `routes/*`) count as high-stakes and every other entry is treated as
secret, so nothing that used to be withheld is suddenly exposed.

**Per-repo base branch.** If one project integrates against a different branch
than the global default (say `staging` instead of `main`), set it in that
repo's git config rather than changing the global setting:

```bash
git config redpen.base-branch staging
```

This beats `REVIEW_BASE_BRANCH` for that repo only, and covers all of the
repo's linked worktrees. Pointing at a nearer, fresher branch also keeps the
review diff small — see the size limit below.

The menu bar app's **Compare against branch** field edits the global
`REVIEW_BASE_BRANCH` only. It does not show or change a per-repo override, so
a repo with an override keeps using it whatever the field says. To see which
base a repo uses, run this in any of its checkouts (no output means it uses
the global default):

```bash
git config --get redpen.base-branch
```

Every report also records the base it was compared against, in its
frontmatter, for example `base: origin/staging@5cb4331…`. If the base branch
is missing from `origin`, RedPen skips the capture and says so; it never falls
back to another branch, because a review against the wrong base reviews the
wrong code.

**Diff size limit.** Reviews are capped at 900 KB of diff (the reviewer's
input limit). An oversized diff is refused outright — a truncated review would
silently miss everything past the cut — and the job lands in `failed/` with
the reason, without spending any model tokens. Shrink the change, or set a
nearer per-repo base branch as above.

Changing the base branch or report folder needs no restart; the next job picks
it up. Changing `REVIEW_TRIGGER` needs `redpen trigger stop|session-end`
instead of a manual edit, since it also re-registers the hook.

## Switching when reviews fire

```bash
redpen trigger stop           # review at the end of every session (default)
redpen trigger session-end    # review only when the whole session ends
```

The change is all-or-nothing. Every host hook file (Claude, Codex, Gemini,
Kimi, Copilot, OpenCode — whichever are installed) is snapshotted first;
`REVIEW_TRIGGER` is only written once every host has registered; and if any
step fails, every hook file is restored byte-for-byte (mode included), the
config keeps its old value, and the command exits non-zero with the real
reason instead of printing success. The menu bar app's trigger picker runs
this same command: while it runs the picker is disabled, and on failure the
picker snaps back to the setting still on disk and shows the error beneath it.

## Cost control: austerity mode

When you want everything cheap for a while (all subagents forced to Sonnet):

```bash
redpen austerity on       # takes effect from your NEXT Claude Code session
redpen austerity status
redpen austerity off
```

It overrides every agent's own model. Turn it on when you're doing a lot of
routine work and don't want Opus spend; turn it off when you're back to work
where the stronger models earn their keep.

## Choosing the routine reviewer

Claude is the default routine reviewer. To use OpenAI Codex instead, install and
authenticate the Codex CLI, then set `REVIEW_USE_CODEX="true"` in `config.sh`.
Sensitive changes still get the Claude Opus pass in addition.

## Checking it's healthy

```bash
redpen status
```

Shows whether the watcher is loaded, whether the hook is registered and under
which event, your current config, whether `claude`/`codex` are on `PATH`,
queue counts, and the five most recent reports.

`redpen health --json` also reports recent capture diagnostics using bounded,
no-follow reads. The menu shows the last three safe diagnostic lines and lets
you dismiss that diagnostic entry without deleting failed-review evidence.

For a full end-to-end test (no real session needed):

```bash
redpen test
```

## Troubleshooting

| Symptom | Likely cause | What to do |
|---|---|---|
| `redpen status` shows watcher not loaded | Not installed, or `--no-launchd` was used | Run `redpen install` (without `--no-launchd`) |
| `redpen status` shows hook not registered | Install didn't complete, or settings.json was edited | Run `redpen install` again |
| No report ever appears | `claude`/`codex` not on the bare launchd `PATH` | Check `~/RedPenReviewQueue/logs/dispatcher-stderr.log`; `redpen status` also reports whether `claude`/`codex` are found |
| Job lands in `failed/` | The reason is appended to the job file | Open its details, resolve the cause, then run `redpen retry JOB.md`; use `redpen dismiss JOB.md` to retain the evidence without retrying |
| Job fails with `diff too large to review` | Branch has drifted far from the base branch, so the diff exceeds the 900 KB cap | Set a nearer base for that repo: `git config redpen.base-branch <branch>` — or wait until the branch merges and shrinks |
| Reviews never flag sensitive files | High-stakes patterns don't match your layout | Add globs for your auth/payments/migration paths to `REVIEW_HIGH_STAKES_PATTERNS` |
| Every job is "high-stakes" (slow, pricey) | High-stakes patterns too broad | Tighten `REVIEW_HIGH_STAKES_PATTERNS` |
| A file you expected reviewed is only listed under `withheld_files` | It matches `REVIEW_SECRET_PATTERNS` (or a custom entry in an old `REVIEW_SENSITIVE_PATTERNS`) | Move that glob to `REVIEW_HIGH_STAKES_PATTERNS` if it is code, not a credential store |
| `redpen trigger` exits non-zero and says a hook file could not be updated | That host's config file is malformed (e.g. invalid JSON) | Fix the named file and re-run; nothing was changed |
| A `.recovered.<id>` file appears in the reviews folder | A consolidation was rolled back after another file took a source report's name | Both files are kept; inspect and remove the one you don't need |
| Reviews disappear briefly from the menu, then return | A consolidation claimed them and either committed or rolled back | Nothing to do — this is the claim step |

The watcher's own output is in `~/RedPenReviewQueue/logs/dispatcher-stdout.log` and
`dispatcher-stderr.log`.

To retry a failed job after its reviewer recovers, use its exact filename:

```bash
redpen retry JOB.md
```

Retry revalidates the source job, confined diff path and hash before publishing
a fresh queued copy. The original job and diagnostics move to `dismissed/` as
evidence. If validation fails, the failed job remains available; capture the
project again if its input is no longer valid.

## Metrics

`~/RedPenReviewQueue/logs/review-metrics.csv` gets one row per job: timestamp,
machine, repo, branch, diff size, whether it was high-stakes, whether the Opus
pass ran, outcome, rough severity counts, and wall time. Open it in any
spreadsheet once a month to see how often the expensive dual review actually
fires and whether it's earning its cost.

## Pausing vs uninstalling

- **Pause:** `launchctl bootout "gui/$(id -u)" ~/Library/LaunchAgents/com.redpen.reviewqueue.plist`.
  Jobs still queue but aren't processed until you `bootstrap` again.
- **Uninstall** with `redpen uninstall`. Add `--purge` to remove the default
  `~/RedPenReviewQueue` and its reviews. A custom queue or reviews directory
  makes the purge stop before uninstalling. Run ordinary uninstall to keep
  those directories. See `TEAM-SETUP.md`.
