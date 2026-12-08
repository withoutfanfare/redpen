# Setting up Red Pen: instructions for an AI assistant

You are an AI coding assistant (Claude Code, Codex or similar). A person has
asked you to install and set up Red Pen on their Mac. Follow this file in
order. Do the steps you can do. For the rest, stop and ask the person to do
them, one at a time, and say what they should see when it works.

Red Pen reviews the code a coding agent changed, in the background, after each
session. Read the [README](../README.md) first if you need the picture.

## Rules

- **Ask before you change anything.** Step 1 tells the person what will change.
  Wait for a clear yes.
- **One step at a time for the person.** Give one action, say what success looks
  like, wait for the result.
- **Do not guess.** If a command fails or the output is not what this file says,
  stop, show the person the real output and ask what to do. Do not retry in a
  loop and do not invent workarounds.
- **Never** use `sudo`, edit the hook files by hand, push anything to GitHub,
  or print tokens, keys or the contents of `.env` files.
- Write to the person in plain, everyday language. Explain any technical term
  the first time you use it.

## Step 1: tell the person what will happen, and get a yes

Say this in your own words:

- Red Pen will be installed from a folder on this Mac. It adds a small command
  called `redpen`.
- It adds a hook (a small automatic trigger) to each coding agent it finds, so
  it runs when a session ends. The agents' settings files are backed up first,
  as `*.redpen-bak`.
- It adds a background job (a macOS `launchd` agent called
  `com.redpen.reviewqueue`) and a folder `~/RedPenReviewQueue` for its queue,
  settings and reports.
- After each session, the code changes are sent to Claude (and Codex, if they
  choose it) for review. This uses their own Claude login and counts towards
  their plan. Diffs and reports otherwise stay on the Mac.
- It can be removed again with `redpen uninstall`.

Wait for a yes.

## Step 2: check what is already here

Run these and note the results. Run them one by one so a failure is clear.

```bash
uname -s                      # must print Darwin (macOS)
git --version
python3 --version
command -v timeout            # GNU timeout, from coreutils
command -v claude             # Claude Code
command -v codex              # optional
```

Then decide:

| Result | What to do |
|---|---|
| Not `Darwin` | Stop. Red Pen needs macOS. Tell the person. |
| `git` or `python3` missing | Ask the person to install the Xcode Command Line Tools: `xcode-select --install`. This opens a window they must click through. |
| `timeout` missing | Run `brew install coreutils`, but only if `command -v brew` finds Homebrew. If it does not, ask the person to install Homebrew from https://brew.sh first, then continue. |
| `claude` missing | Ask the person to install Claude Code using Anthropic's official instructions, then log in by running `claude` once. Wait. |

Next, prove Claude Code is signed in. This makes one very small request:

```bash
claude -p "Reply with the single word: ok"
```

If it does not print `ok`, ask the person to run `claude` in a terminal and
sign in, then try again.

## Step 3: get the code

Ask the person where they keep tools. If they have no preference, use
`~/redpen`. Then:

```bash
git clone git@github.com:withoutfanfare/redpen.git ~/redpen
cd ~/redpen
```

If the clone fails with a permissions error, the person does not have access
to the repository yet. Stop and tell them. Do not try another address.

Stay on the default branch (`main`). Do not check out anything else.

## Step 4: ask four questions in one message

Ask all four together, offer the default, and wait for the answers.

1. **Base branch.** "Which branch do your changes usually merge into?" Default
   `main`. Common answers: `main`, `master`, `develop`, `staging`. Reviews show
   what changed compared with this branch.
2. **Codex as a second opinion.** Ask only if `command -v codex` found it.
   "Do you want Codex to give a second opinion on risky changes?" Default no.
3. **Folders to skip.** "Are there folders that hold notes, not code, which
   Red Pen should never review?" Default none.
4. **Menu bar app.** "Do you also want the optional menu bar app, which shows
   waiting reviews at a glance?" Default no. It needs a full Xcode and a
   code-signing identity, so only continue with it if they say yes (see step 9).

## Step 5: install

```bash
cd ~/redpen
./redpen install
```

Expect the output to end with lines that start `redpen installed:`. If it
prints `missing required dependencies`, go back to step 2.

Then apply the answers from step 4 by editing `~/RedPenReviewQueue/config.sh`.
These are Bash assignments. Change the existing line. Do not add a second one.

| Answer | Setting |
|---|---|
| Base branch | `REVIEW_BASE_BRANCH="develop"` (use their branch) |
| Codex wanted | `REVIEW_USE_CODEX="true"` |
| Folders to skip | `REVIEW_SKIP_PATHS=("$HOME/notes" "$HOME/other")` |

Check the file still loads:

```bash
bash -n ~/RedPenReviewQueue/config.sh && echo ok
```

## Step 6: make sure the `redpen` command is on the path

```bash
command -v redpen
```

If that prints nothing, `~/.local/bin` is not on their path. Ask permission,
then add this line to their shell profile (`~/.zshrc` for zsh) and tell them to
open a new terminal:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

The hooks use the full path, so reviews work either way. This is only so the
person can type `redpen`.

## Step 7: things only the person can do

Say plainly that these need them:

1. **Restart any open coding-agent sessions** (Claude Code, Codex and so on).
   They only pick up the new hooks when they start.
2. **If they use Codex:** Codex asks the person to trust a new hook the first
   time it starts. They must approve it themselves in Codex.

Wait until they say they have done it.

## Step 8: prove it works

```bash
redpen status
redpen test
```

`redpen test` plants a bug in a made-up change and waits for the review. It
makes one real request to Claude, so it can take a few minutes. It needs the
queue to be empty. Success is a line starting `PASS: redpen test`.

If it prints `FAIL`:

1. Run `redpen status` and read it.
2. Read the last lines of `~/RedPenReviewQueue/logs/dispatcher-stderr.log`.
3. Show the person the real output and say what you think is wrong. Do not
   change settings to make the test pass.

## Step 9: the optional menu bar app

Only if they said yes in step 4. It needs the full Xcode app (not only the
Command Line Tools) and a code-signing identity, for example a free Apple
Development certificate. Ask the person to install Xcode from the App Store if
`ls /Applications/Xcode.app` fails. Then:

```bash
cd ~/redpen/redpen-bar
./scripts/install.sh
```

If it stops with a signing error, tell the person. They can set
`REDPEN_SIGNING_IDENTITY` to a certificate name from Keychain Access. Do not
continue past a signing failure. The `redpen` command works without the app.

## Step 10: hand over

Tell the person, in a few plain lines:

- What you installed and where (`~/redpen`, `~/.local/bin/redpen`,
  `~/RedPenReviewQueue`).
- That reviews now run on their own after each coding session that changes
  code, and appear in `~/RedPenReviewQueue/reviews`.
- Which answers you applied, and what `redpen test` printed.
- The three commands worth knowing: `redpen status`, `redpen update` (checks the
  signature on the newest release and asks first) and `redpen uninstall`.
- Anything you could not do, or that they still need to do.

Do not describe it as done unless `redpen test` printed `PASS`.
