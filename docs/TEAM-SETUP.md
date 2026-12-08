# Automatic Code Review: Set-Up Guide

**Bottom line:** this gives you a second pair of eyes on every change you make,
automatically. You finish a coding-agent session, and a minute later a review of
the code you just changed is waiting in a folder. You don't run anything, and
only the request to the configured review model leaves your machine.

Think of it as a senior engineer who quietly reads over your shoulder after each
session and leaves notes, without you ever having to ask.

## Why you'd want it

- **Catch bugs and security holes before the PR.** Issues get flagged while the
  change is fresh in your head, not days later in review.
- **Zero effort.** It runs in the background when a session ends. There's nothing
  to remember and nothing to type.
- **Sharper eyes on the risky stuff.** Changes touching auth, payments, or
  migrations automatically get a deeper security pass from a stronger model.
- **Private and local.** Diffs and reports stay on your machine. The only thing
  that goes out is the request sent to the configured review model.
- **Cheap by design.** Routine review runs on a mid-tier model; the expensive one
  is reserved for the changes that warrant it.

## How it works

Two moving parts, working as a chain:

```bash
session ends → diff captured → dropped in a queue → reviewed → report saved
                                                  (Claude, + a security pass
                                                   on risky changes)
```

1. A completion hook fires when a supported coding-agent session ends. It grabs
   the diff of what changed and drops a small job file into a queue folder.
   Install registers Claude Code, Codex, Gemini CLI, Kimi CLI, Copilot CLI, and
   OpenCode when they are present.
2. A **launchd watcher** spots the new job within a second and reviews it.
   Sensitive changes also get a second security review from Opus, and the two
   are merged into one report.

Reviews only happen when a non-excluded file actually changed. Chat-only sessions
produce nothing, and the same diff is never reviewed twice within 24 hours.

## Installing it

1. Get `redpen` onto your machine: clone this repo, or download the single
   `redpen` file on its own.
2. Run the installer:

   ```bash
   ./redpen install
   ```

   This copies `redpen` onto your `PATH`, creates the queue folders and a
   config file at `~/RedPenReviewQueue/config.sh`, installs the reviewer agent,
   loads the `launchd` watcher, and registers the available agent hooks. If you
   had an older Red Pen install, it cleans those up too.
3. **Restart any open coding-agent sessions** so they pick up the new hooks.
4. Check it worked:

   ```bash
   redpen test
   ```

   This drops a synthetic job with a planted bug in it and waits for a
   report to appear. `PASS` means the whole pipeline (hook, queue, watcher,
   reviewer) is working end to end.

That's it. From here, reviews happen automatically at the end of every
session.

### Your four decisions

`redpen install` uses sensible defaults, all changeable afterwards in
`~/RedPenReviewQueue/config.sh` or with `redpen config`:

| Decision | Default | What it controls |
|---|---|---|
| Base branch | `main` | Reviews cover what changed on your branch vs this branch. Use `develop` if that's your integration branch. |
| Report folder | `~/RedPenReviewQueue/reviews` | Where finished reports are saved. Any folder; created if missing. |
| Cross-vendor (Codex) | `false` | `true` adds an OpenAI Codex opinion alongside Claude. Needs the Codex CLI. |
| Sensitive paths | *(generic list)* | Files matching these get the deeper security review. Tune to your stack. |

**What you need first:**

- **macOS.** The background trigger uses `launchd`.
- **Claude Code**, installed and logged in, with access to Opus and Sonnet (the
  default review backend).
- **git** (you almost certainly have it).
- **Optional capture hosts:** Codex, Gemini CLI, Kimi CLI, Copilot CLI, and
  OpenCode. RedPen registers whichever are installed.
- **Optional review backend:** the OpenAI Codex CLI.

## Using it day to day

Once it's in, there's almost nothing to do. The essentials:

- Reviews run **only when code changed** vs your base branch.
- The **same diff is reviewed once** (deduped for 24h).
- Everything is **local**. Only the review request leaves your machine.
- A failed review lands in `~/RedPenReviewQueue/failed/` with the reason, and the queue
  keeps going.

For the full operating guide (config knobs, reading a report, cost control,
health checks, troubleshooting) see `USAGE.md`.

## Uninstalling

```bash
redpen uninstall            # removes the hook, watcher, agent, and binary; keeps past reports
redpen uninstall --purge    # also deletes ~/RedPenReviewQueue (queue state and reports)
```

## Security notes

Two safeguards are built into the pipeline, because a job file is untrusted
input (anything with disk access can drop one in `~/RedPenReviewQueue/inbox/`):

- **No `eval` of job files.** Frontmatter is read positionally into fixed
  variables, so a crafted key can't inject a shell command.
- **`diff_file` is confined to `~/RedPenReviewQueue/diffs/`.** A job can't point
  redpen at `~/.ssh/id_rsa` (or any other file) to read and ship its contents
  to a model.
