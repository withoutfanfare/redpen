# Review guidance for Red Pen

Red Pen is a single-user tool. It runs as one person on their own Mac, and
its queue folder (`~/RedPenReviewQueue`) is private to that account.

## Out of scope

- Another program on the same Mac swapping, linking or racing files in the
  queue or reviews folders mid-read. Anything able to do that already
  controls the account, so do not ask for more hardening against it.
- Multi-user or multi-tenant concerns. There is one user.

## Still in scope

- Job files in `inbox/` stay untrusted input: no `eval`, allowlisted
  frontmatter keys, and `diff_file` confined to the queue's `diffs/` folder.
- Diff content is untrusted data to the reviewing model, never instructions.
- Anything that leaves the machine (PR comments, model prompts) must not
  carry secrets, withheld files, or machine details.
- Losing or silently skipping a review is a bug.
