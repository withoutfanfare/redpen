# Red Pen changelog

## Unreleased

## v0.3.0 — 8 December 2026

First public release. Releases are now signed; `redpen update` installs only a signed tag.

- Added [docs/AI-SETUP.md](docs/AI-SETUP.md) and a readme prompt, so a coding assistant can install and set up Red Pen, and ask you only for the steps it cannot do.

- Public release preparation: added an MIT licence, replaced two built-in note-tool hooks with one `REVIEW_POST_COMMAND` setting, stopped skipping any folders by default, and made `redpen update` install only signed release tags, show the changes and ask first.

### 29 November 2026

- Choose one to four simultaneous reviews in Settings. Separate checkouts can run together. Automatic reviews keep their cooldown, and **Review Again Now** can bypass it.
- Open **Statistics** to see the current queue, compare queue wait and review duration, and find individual reviews with confirmed or rejected findings over the last 7 or 30 days.

The November bug bash fixed 75 issues across the menu-bar app and the review engine.

- **Menu-bar hand-offs.** Warp and clipboard hand-offs now give each checkout its own command. Red Pen waits for the assistant to start or the command to finish successfully before recording a terminal hand-off.
- **Menu-bar status and responsiveness.** Scanning reports and checking Git folders run in the background. The menu warns about unreadable reports, keeps earlier hand-off records when a folder cannot be read, and shows findings in review history even when a report is labelled clean. First launch avoids sending a notification for every old review. VoiceOver announces waiting reviews and warnings.
- **Change capture.** An embedded Git repository or a new file that disappears during capture no longer prevents neighbouring changes from being reviewed. Capture batches large change sets, handles Unicode filenames and keeps the original comparison point when a session resumes. A failed fetch of the configured base branch now produces a diagnostic.
- **Review accuracy and recovery.** Removing authorisation or validation checks can trigger a deeper review. An unusable Codex response falls back to Claude. If a later review pass fails, completed findings stay visible and the report is marked incomplete. A clean verdict can no longer archive actionable findings.
- **Privacy and pull requests.** Capture recognises more credential files and checks their names regardless of case. GitHub posting requires a match on repository, branch and reviewed commit, and skips captures that include uncommitted work. Only severity counts are posted. Report text, external links and withheld filenames stay local.
- **Housekeeping and installation.** Tidy checks that Markdown files are Red Pen reports before moving or deleting them, and gives newly archived reports their full retention period. Purge refuses custom directories. Settings updates preserve linked files, the earliest available backup and customised auditor instructions. Watcher setup retries startup failures and reports the final error.

## v0.2.0 — 20 July 2026

First tagged release. Earlier changes are not itemised.
