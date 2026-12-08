# Releasing Red Pen

`redpen update` installs only a release tag (`v*`) that is signed with a key
you have pinned. This page is for the maintainer who signs releases.

## One-time setup

1. Make a signing key. A separate key, with a passphrase, keeps it apart from
   the keys you log in with:

   ```bash
   ssh-keygen -t ed25519 -C "redpen release signing" -f ~/.ssh/redpen_release
   ```

2. List the public half in the `allowed_signers` file at the root of the
   repository. The line is `*`, then the key type and key, with no comment:

   ```bash
   printf '* %s\n' "$(cut -d' ' -f1,2 ~/.ssh/redpen_release.pub)" >> allowed_signers
   ```

3. Commit `allowed_signers`. Anyone who installs from a clone gets it with the
   code. `redpen update` copies it to `~/RedPenReviewQueue/allowed_signers` the
   first time it runs, from the checkout they already had. After that, a new
   commit cannot change which keys are trusted.

## Each release

1. Update `CHANGELOG.md` and `REDPEN_VERSION` in `redpen`, and commit.
2. Sign and push a tag:

   ```bash
   git -c gpg.format=ssh -c gpg.ssh.program=ssh-keygen -c user.signingkey=~/.ssh/redpen_release tag -s v0.3.0 -m "v0.3.0"
   git push origin v0.3.0
   ```

3. Check it: `git -c gpg.format=ssh -c gpg.ssh.program=ssh-keygen -c gpg.ssh.allowedSignersFile=allowed_signers verify-tag v0.3.0`.

`gpg.ssh.program=ssh-keygen` is there on purpose. Some git configs hold an empty
`gpg.ssh.program`, which makes signing fail with `cannot run`.

Never move or re-use a tag. A client that already fetched it will refuse the
new one, which is what you want.

## Changing the signing key

Add the new key to `allowed_signers`, release, then ask users to replace
`~/RedPenReviewQueue/allowed_signers` with the new file. Do it out of band: a
file inside the repository is not trusted for this.

## Following the branch tip

`redpen update --head` skips the signature check and follows the branch tip.
It is for people working on Red Pen itself.
