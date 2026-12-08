# redpen-bar

A macOS menu bar companion for [redpen](../README.md). It shows your reviews at
a glance, grouped by project, so you never dig through the queue and reports
folders by hand.

Choose **Open Waiting Reviews** in the RedPen menu, or open RedPen from Spotlight or Finder.
Press **⌘F** in the window to search by project, branch or finding headline. Matching reviews
appear under their project names. Clear the search to return to the full project menus.
The window remembers its size and position. A lease notification opens it at the relevant
checkout, as does a review notification while that report is still waiting. Choose **Show All Waiting Reviews** to return to the full queue.

## What it shows

A fixed header names what is going on in one line ("13 waiting · 1 reviewing ·
2 queued", or "All caught up"). Below it, one scrolling list:

- **Waiting for you** — reviews grouped by project, newest project first. Each
  project shows its count and its findings in words ("10 high · 25 medium");
  only high severity is coloured. Open a project to see its reviews by branch
  and time. Copied commands stay here until a terminal hand-off succeeds.
- **Handed off** — reviews whose terminal launch macOS confirmed. Expand this
  section to inspect a review or send it again.
- **In progress** — the reviews running now and anything
  queued behind it.
- **Failed** — each failed review with its reason and a direct **Retry**.
- **History** — collapsed by default; the 25 most recent finished reviews and
  how each ended. Expand it and type a project name, path or branch to search all
  retained history, including older reviews.

When something about RedPen itself needs you, a single tinted banner appears at
the top. Capture problems are grouped per project in plain words ("Couldn't
capture changes in 2 projects"), with detail one click away and a **Clear**
action that leaves failed reviews available to retry. With an empty queue,
a setup problem leads the panel and its recovery instructions are visible
immediately. A healthy idle queue shows **All caught up**.

Feedback appears at the bottom of the panel. For a hand-off it names the
checkouts that opened and any commands to paste or retry. Larger batches show
counts and expandable checkout details. **Retry Hand-off** repeats failed deliveries or terminal launches that fell back to a clipboard copy. RedPen rechecks the affected reviews and their checkouts before trying again. Problems and detailed notices stay
until dismissed. Dismissing a waiting review offers **Undo** in that line. The
header menu also offers **Undo Dismiss** for the most recent dismissal in this session.

The menu bar icon is monochrome, like every other menu bar item: a pencil with
the waiting count, or a warning triangle when something needs attention.

## Actions

Every secondary action lives in an ⋯ menu, so rows stay calm until you need them.

- **A review** (click its row): **Hand Off** is the primary action, then
  **Preview** (the report inline, in a bounded scrolling panel) and **Dismiss**
  (moves the report into History as **Archived**, even if its checkout is gone). Its ⋯
  menu has **Hand Off With** (any assistant, either delivery), **Open Report**,
  **Show in Finder**, **Copy Fix Prompt** and **Copy Report Path**. A quiet line underneath says who
  reviewed it and whether sensitive files were withheld. If verification drops a
  high-severity finding and the report needs a decision, **Review Decision** or
  Return opens the dropped list. **Hand Off** is available there. A verifier
  failure is labelled separately.
- **A project** (its ⋯ menu): **Dismiss All** moves its waiting reviews to History.
  **Undo Dismiss** restores the batch. Reviews already handed off stay with their agent.
  **Pause Project Reviews** skips future captures across all of the project’s
  worktrees. Already queued reviews can finish. To resume, use the project menu
  or **⋯ → Resume Project Reviews** in the header, even when the queue is empty.
  When several checkouts have waiting reviews, **Copy command**, Warp hand-offs
  and **Copy Fix Prompt** let you choose the checkout before copying. Other actions include
  **Review Again Now**, **Consolidate Reviews** when eligible, open
  the project folder in your terminal, or copy its path.
- **A failed review**: **Retry**, and in its ⋯ menu **Show Details**, **Show in Finder**, **Review
  Again Now** and **Dismiss**. Retry and dismiss use the CLI's evidence-
  preserving lifecycle commands.
- **A review in History**: click to open the report, or right-click for **Show in Finder** and the project pause or resume action.
- **The app** (⋯ in the header): **Statistics**, **Refresh** (⌘R), **Tidy Up Old Reviews**,
  **Undo Dismiss** (⌘Z, when available), **Settings…** (⌘,) and **Quit** (⌘Q).

Review Again Now captures the exact recorded checkout after validating its
repository identity and branch. A missing or reused checkout fails with restore
guidance instead of silently using another checkout. Handoff compares the
recorded common Git directory identity and verifies that the captured commit
still exists. Attached checkouts must retain the recorded branch; detached
checkouts must retain the exact captured commit. Older reports without identity
remain readable, but require Review Again Now before handoff.

## Parallel reviews and statistics

Choose a limit of one to four simultaneous reviews in **Settings**. The default
is one. A higher limit lets different checkouts run together. Automatic captures
still respect the cooldown. Choose **Review Now** on a cooling-down row (or
**Review Again Now** in the project menu) to bypass that delay and join
the ready queue. Lowering the limit lets reviews already running finish.

Open **Statistics** from the header menu to see what's running, what's ready
and what's cooling down. Choose seven or thirty days and a project to see how
long reviews waited once ready, how long they took, and which reviews received
useful feedback. The window uses retained local records. Tidy keeps the
newest 1,000 run records by default, so a busy installation may show only part
of the selected period. Older reviews can lack queue timing. Feedback counts each
submitted label. **With confirmed findings** shows reviews that received at least
one valid label. A review
without feedback has an unknown outcome for usefulness.

## Consolidating reviews

**Consolidate Reviews** appears in a project's ⋯ menu only when that project has
at least two waiting, unsent reviews sharing the exact repository, branch, and
worktree. Disputed or unchecked reports keep their original evidence for
inspection. The menu action invokes `redpen consolidate --project <absolute-repo-path>`
and each eligible group produces its own report.

Sonnet merges same-root-cause findings while retaining unique findings and
disagreements. The CLI claims the source reports into a private folder before
the model runs, so they drop out of the waiting list for the duration. If
consolidation fails they come straight back; on success they move to
`reviews/superseded/` for 30 days and the consolidated report appears in the
waiting list. The panel's notice line reports the result when it finishes.

RedPen also consolidates automatically: after each review that lands in the
waiting list, it merges that project's eligible overlapping reviews. Use the
menu action (or the CLI's `--dry-run` to preview groups) for anything it left.

## Hand off to an LLM

Lease features are optional. They need a separate helper called `wt-lease` at `~/.local/bin/wt-lease`, which is not part of this repository. Without it, the app works as normal and shows no lease warnings.

Open the project’s **⋯** menu to see who holds each checkout’s lease. Above
**Hand Off**, RedPen shows the tool, full session ID and expiry, or says the
checkout has no active lease. The watch and open-session actions show the recorded branches. The menu checks again each time you open it.
Choose **Notify When Checkout Is Free** for a one-off notification. RedPen checks
the lease every 30 seconds while running and remembers the request across launches.
Click the notification to open that checkout’s waiting reviews. To cancel, use
**Cancel Lease Alert** in the project or header menu.

For a local Codex or Claude lease, choose **Copy Fix Prompt and Open Session**
under the holder. RedPen rechecks the owner, copies the eligible reviews for
that checkout and opens the existing chat. Paste when ready. Claude sessions
need a matching Desktop record or an existing Remote Control link. If the
chat cannot be opened, the prompt stays on the clipboard for manual paste.
Copying a prompt leaves the reviews waiting. Terminal hand-offs also recheck
the lease before opening an agent.
Dismissing and restoring reviews only move report files and need no checkout lease.

Hand Off and Copy Fix Prompt use the same instructions for each checkout.
They name the branch and reports, ask the assistant to verify findings, fix
valid issues, explain skips and report its checks. Fully handled reports go
into `implemented/`. Blocked and partly handled reports stay waiting.

- **Assistants**: Claude, Codex, OpenCode, or Kimi. The exact command for each
  (e.g. `claude`, `codex exec`) is editable in Settings, so you can match your
  own setup.
- **Delivery**: copy the command, or open it in your terminal of choice —
  Terminal, iTerm, or Warp (only the ones you actually have installed are
  offered).
- **One command per checkout.** Terminal and iTerm can start a command in each
  checkout. Warp and clipboard delivery let you select one checkout per paste.
  A single failed terminal launch can fall back to copying its command. If several
  launches fail, choose the affected checkouts individually in the project menu.
- **Terminal confirmation** comes from the hand-off script running a child process
  or reporting a successful exit. The interactive login shell loads assistant
  aliases from your zsh configuration. If the dispatch record cannot be saved
  after delivery, the notice says so.
- **Delivery labels record what happened**, such as command copied or opened in
  a terminal (hover the paper-plane). On a sent review the button reads **Hand
  Off Again** and resends the command.
- **Shared lock**: the app holds the same lock as `redpen consolidate` and
  `redpen tidy` from the moment it rescans until the sent-records are saved, so
  a report can't be consolidated out from under a hand-off. If the CLI is busy
  the notice says "Reviews are busy · try again".

Set your default assistant, default delivery, terminal, and the per-assistant
commands in the app's Settings window. They are stored in `config.sh` alongside
the rest (as `REVIEW_HANDOFF_*` keys).

## Build and install

    ./scripts/install.sh

The installer signs the complete bundle with an Apple Development identity from
your keychain. Set `REDPEN_SIGNING_IDENTITY` to the certificate name or fingerprint
to select another Apple-issued signing identity. It verifies the signature and
bundle identifier before replacing `/Applications/RedPen.app` and again after
installation. Relaunch RedPen and allow notifications when macOS asks.
Turn on “Launch at login” in Settings to start RedPen with each login.

## Where it reads from

Folder locations and the everyday review settings come from
`~/RedPenReviewQueue/config.sh` (the same file redpen uses), so the app always
matches your redpen setup — there's nothing to set up twice. The queue folder is
read-only in Settings because relocating it also requires moving pending work
and reinstalling the launchd watcher. The app writes the report folder, routine
reviewer, base branch, and hand-off settings there. Editable text settings use
explicit saves and display write errors; custom assistant commands live under
Advanced. The login-item toggle rereads the registered state and reports errors.
Edits preserve comments, the sensitive patterns array, and unrelated keys. The
**When reviews run** picker instead invokes `redpen trigger`, which updates the
same config and re-registers the matching Stop or SessionEnd hook as one
all-or-nothing change. The picker is disabled only while that change runs; if
the CLI reports a failure (say, a malformed hook file for one of the agents),
the picker returns to the value still on disk and the reason is shown beneath
it. Changing a folder re-points the app immediately. You can still edit the
file by hand — the app picks up the change on its next run. Set `REVIEW_CONFIG`
in the app's environment to point it (and the CLI it launches) at a different
config file, which is how the acceptance checks run against disposable state.

## Tests

    ./bin/test

(uses Xcode's toolchain when installed: Command Line Tools on macOS 27 cannot
expand SwiftUI's macros) covers the pure logic (config resolution, frontmatter parsing, the review
model, folder scanning, grouping, the file actions, the hand-off command and
settings, the dispatch log, the command runner and the hand-off coordinator)
plus behavioural tests of the app's stores: asynchronous tidy, trigger
success/failure feedback, hand-off recording only after confirmed delivery,
partial delivery, checkout-specific clipboard delivery, lock contention against the
CLI's lock, and refresh ordering. `./bin/test` is a thin wrapper around
`swift test`. In a restricted environment, Swift's caches must be writable;
use temporary `CLANG_MODULE_CACHE_PATH`, `SWIFTPM_MODULECACHE_OVERRIDE`,
`--cache-path` and `--scratch-path` locations. Folder-watcher tests exercise file creation and folder replacement. Live notification delivery,
login items and the installed menu remain manual checks.
