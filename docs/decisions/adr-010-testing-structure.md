# ADR-010: Testing structure

**Date:** 2026-08-18
**Revised:** 2026-12-21
**Status:** Accepted
**Review-order:** 10 of 11 (references ADR-001, ADR-002, ADR-003, ADR-006, ADR-007, ADR-009, ADR-011)

**Context:** Both add-ons have bats test suites that run against real DDEV
projects.

| | ddev-drupal-code-quality | ddev-module-developer 0.3.1 |
|---|---|---|
| Tests | 65 in 2 files | 405 in 16 files |
| What they cover | Setting up a site: the installer and its prompts, config seeding and conflicts, editor shims and VS Code settings | Matching Drupal.org CI for a module: variants, `checks`, CI variables, the upstream cache, the Drupal CMS job, environment warnings |
| Project per | Test, for most tests | File, shared by that file's tests |
| CI time per DDEV version | 21 to 24 minutes | 12 to 17 minutes per shard, two shards in parallel |
| Nightly | | Passing |

The two suites overlap very little. Sorted by subject, only installing and
removing the add-on is tested the same way by both. Where both have tests on
one subject, such as default scope, they test different behavior.

The first draft of this ADR sorted tests into three layers by what the
installer had chosen: core, site and contrib. Mode is now detected for each
run (ADR-001), so there is no site install or contrib install to sort by.

## Decision

### One suite, both sets of tests

The merged add-on's suite is ddev-module-developer's files plus
ddev-drupal-code-quality's. Nothing is dropped for being a duplicate except
the install and removal tests, which are merged into one file.

Tests stay organized as one file per feature, which is how
ddev-module-developer's are laid out. ddev-drupal-code-quality's 55-test
`test.bats` is split along the same lines: installer and config seeding,
dependency prompts, editor shims and VS Code settings, default scope, and the
fix commands.

There are no layers.

### Mode is a tag

A test whose result depends on mode is tagged `custom` or `contrib`, so
either mode's tests can be run alone. A test that does not depend on mode
carries neither tag.

### A shared project for command tests, a fresh one for installer tests

Tests of how a command behaves share one DDEV project per file, started once
for the file, as in ddev-module-developer.

Tests of the installer get a fresh project each. What the installer does
depends on what is already in the project: existing config files, lockfiles,
editor settings, an earlier install. A test has to control that starting
state, and a project another test has installed into cannot give it. This
covers nearly all of ddev-drupal-code-quality's suite: 52 of the 55 tests in
`test.bats` run the installer themselves, with 21 different combinations of
install options. They keep that shape.

The set of installer tests is not fixed, though. The merge changes what the
installer can do, so some combinations go and others arrive:

| Change to the installer | Effect on its tests |
|-------------------------|---------------------|
| Tools come from the image; dependency prompts become optional and default to skip (ADR-002) | Fewer combinations of PHP and Node install options. Today 19 tests cover those prompts |
| The "replace, skip or abort" prompt on re-install gives way to the checksum record (ADR-003) | Conflict-mode tests are replaced by tests of untouched, edited and outdated files |
| The installer asks site, contrib or both (ADR-001) | New: each answer, interactive and not |
| The settings file is written only when the project differs from the defaults (ADR-004) | New: standard and non-standard projects |
| The installer stops when ddev-drupal-contrib is present (ADR-009) | New: one test |

Which tests go and which arrive is settled with each implementation ticket.

The stand-ins ddev-module-developer uses for the tools, Composer and the
upstream templates are kept, so that most tests need no network.

### The workflow

ddev-module-developer's workflow is adopted:

- DDEV stable and DDEV HEAD.
- Shards run in parallel. The number of shards is set by run time, not by
  subject.
- Tests that need the network or a real build are tagged `release`. Pull
  requests and pushes skip them; the nightly run includes them.
- `full` and `node`, ddev-drupal-code-quality's tags for a full Drupal
  install and for Node package installs, are kept and treated like `release`.

The maintenance checker is already a workflow of its own and stays that way.

Run locally, the suite runs one file at a time by default. Several DDEV
projects starting at once have crashed DDEV's router on a developer machine.
CI keeps running several files at once.

### Tests that change with the decisions

Many of ddev-module-developer's tests assert behavior that the other ADRs
change. They are rewritten with the code, not carried over:

| Tests | Why they change |
|-------|-----------------|
| Core's `node_modules` taking precedence over the project's | ADR-002: Node tools never come from core |
| Variants in `checks`: prompts, remembered answers, kept and stale builds (most of 77 tests) | ADR-011: no prompt; builds that `checks` makes are temporary |
| The Drupal CMS job (29 tests) | ADR-011: the upstream script is run instead of a copy of its steps |
| Plain `checks` running PHPUnit and variants | ADR-007: the default is the fast set |
| `MODULE_DEVELOPER_*` variables | ADR-011: settings file keys |
| `--preview` on the fix commands | ADR-006: removed; the test becomes "the flag is an error" |

### New tests the decisions need

- Mode detection, and a run that mixes a custom pass with contrib passes
  (ADR-001).
- The settings file: both lists, an unreadable file, an unknown
  `checks_options` name (ADR-004, ADR-007).
- `--ci`, `--tests`, `--fast` and the summary of what was left out (ADR-007).
- A build made by `checks` is gone after the run, including a failed or
  interrupted run; a kept build is left alone (ADR-011).
- The upstream Drupal CMS script: run in a copy, server stopped afterwards
  (ADR-011).
- The installer stopping when ddev-drupal-contrib is present (ADR-009).
- Seeded configs and the checksum record (ADR-003).

### Process

Every implementation ticket carries the test that proves it.

## Rationale

The suites test different halves of the merged add-on, so the merged suite
needs both. Sorting 405 passing tests into a new scheme would be work with
nothing to show for it, and a per-feature file already says what a test is
about.

ddev-module-developer runs six times as many tests in less time, mainly
because its tests share a project and use stand-ins for the tools. That
suits tests of command behavior and is kept for them. It does not suit
installer tests, whose subject is the change from one project state to
another, so those keep paying for a project each.

A suite that arrives failing teaches everyone to ignore it. Rewriting the
affected tests in the same change as the code they test keeps the suite
passing at every step.

## Consequences

- The work is mostly rewriting, not merging. On the order of a hundred of
  ddev-module-developer's tests change with ADR-002, ADR-007 and ADR-011. The
  count is an estimate from the test titles.
- The installer tests remain the slow part of the suite, at 21 to 24
  minutes today. They run as their own shard so they do not hold up the
  rest. Their number, and so that time, will move with the installer
  changes above; whether it ends up higher or lower is not known yet.
- CI runs more jobs per push than either add-on does today.
- ddev-module-developer's fixtures were written against its bundled configs.
  Where the merged add-on uses an upstream config instead (ADR-003), a
  fixture that passed may fail and has to be corrected. The first draft
  named `clean_module/js/good.js` as one case; that has not been rechecked.
