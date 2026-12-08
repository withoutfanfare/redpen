# CLAUDE.md

Guidance for this repository lives in AGENTS.md, so the two cannot drift apart.

@AGENTS.md

## Lessons

- Never run `redpen install` (or `redpen update`, which calls it) in a test
  sandbox without `--no-launchd`. The launchd label `com.redpen.reviewqueue`
  is shared, so a bootstrapping run in a fake `$HOME` still hijacks the real
  user agent — the watcher silently ends up pointing at the scratchpad copy.
  Re-run the real `./redpen install` to restore it.
- No apostrophes in heredocs nested inside `$( )` (e.g. the `DEDUPE_HIT` block
  in `cmd_hook`). macOS system bash 3.2 miscounts the unpaired quote and fails
  to parse the rest of the file, while bash 5 accepts it — so `bash -n` passes
  and the test suite still breaks. Check with `/bin/bash -n redpen`, not just
  `bash -n`.
