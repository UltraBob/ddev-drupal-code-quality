# ADR-006: Preview mode removal

**Date:** 2026-08-18
**Revised:** 2026-12-21
**Status:** Accepted
**Review-order:** 6 of 11 (referenced by ADR-007)

**Context:** `eslint-fix` and `prettier-fix` in ddev-drupal-code-quality take
a `--preview` flag. It copies the working tree with `tar`, runs the fixer on
the copy, diffs the two trees, rewrites the diff's headers with `sed`, shows
the result and asks whether to apply it. This is about 350 lines across the
two commands. `stylelint-fix` dropped `--preview` in an earlier release.
ddev-module-developer has no preview on any command.

A draft change (PR #56) rebuilt the `prettier-fix` preview so that it copies
nothing: it asks prettier which files it would rewrite and diffs each file
against prettier's own output. It has not been merged or reviewed.

## Decision

Remove `--preview` from `eslint-fix` and `prettier-fix` in 2.0. Passing the
flag stops the command with a message that names `git diff` as the
replacement, as `stylelint-fix` does today.

The rebuilt preview from PR #56 is not adopted either. No fixer in the merged
add-on has a preview, including `checks-fix` (ADR-007).

## Rationale

Code under version control already has a preview and an undo. Running the
fixer and reading `git diff` shows exactly what changed, with the staging and
revert tools the developer already uses. A second mechanism for the same job
earns very little.

The copy-based preview is also the riskiest code in the add-on. It is the
most exposed to large repositories, symlinks, file names with spaces and file
sync timing, and when it goes wrong it shows a preview that differs from what
applying would do, without an error. Four review rounds of the prettier
wrapper each found a new case of that.

The rebuilt preview removes the copy and with it most of those failures. It
is still a prompt, a patch file and an apply step that the add-on would own
and test, for a job `git diff` does. Keeping it would also mean building the
same thing for `eslint-fix`. That is not worth carrying when the wrappers are
meant to stay thin.

## Consequences

- `--preview` on `eslint-fix` or `prettier-fix` is an error that names the
  replacement. This is a breaking change, so it lands in 2.0.
- About 350 lines and their tests are deleted.
- Reviewing a fix takes two steps, running the fixer and reading the diff,
  where preview took one.
- A project that is not under version control has no way to see or undo what
  a fixer changed. The documentation for the fix commands says so.
- PR #56 is closed. Its other change, running the prettier wrappers from the
  project root, is overtaken by ADR-004.
