# ADR-003: Config provenance and drift checking

**Date:** 2026-08-18
**Revised:** 2026-12-16
**Status:** Accepted (revised after review on PR #72 and ddev-module-developer 0.3.x)
**Review-order:** 3 of 10 (no dependencies)

**Context:** Every tool needs a default config for when the project has not
written its own. The two add-ons got theirs differently.

- ddev-drupal-code-quality ships copies of eight upstream files, keeps them
  current with a weekly sync PR, and copies them into the project root at
  install.
- ddev-module-developer 0.3.x writes nothing into the project. For phpcs and
  cspell it fetches the Drupal.org templates' own file for the templates
  version the module uses, keeps it in a cache outside the project, and falls
  back to a bundled copy offline. For eslint and stylelint it uses the site's
  Drupal core configs when it can, and hand-written bundled configs otherwise.

The first version of this ADR chose shipped copies and rejected the runtime
download, because at the time that download wrote into the user's working
tree and needed the network to lint. Neither is true of 0.3.x.

Two things drive the revision. Shipped copies only stay current if a
maintainer merges the sync PR and users then update the add-on, and neither
happens reliably. And on PR #72 Martin asked for an alternative to seeded
files carrying no ownership marker.

## Decision

### One source for each default, in both modes

- **phpcs, phpstan, cspell:** the Drupal.org GitLab templates' asset files,
  fetched through ddev-module-developer's cache. In contrib mode the version
  is the one the module's `.gitlab-ci.yml` uses. In custom mode it is the
  templates' default version. The cache lives outside the project and
  refreshes daily. A copy bundled with the add-on is the offline fallback.
- **eslint, stylelint, prettier:** the config files in the site's own Drupal
  core (`web/core/`). This is where Drupal.org CI takes them from, and they
  always match the installed core version. The add-on ships no copies of
  them.

ddev-module-developer's hand-written eslint and stylelint configs are dropped.
They have drifted from core's and are more permissive than CI.

Nothing is fetched into the project, and no lint run fails for lack of a
network connection.

### Sites still get config files at the project root

When the installer seeds site configs (ADR-001), it copies each file from the
source above and applies the add-on's amendments: the custom code paths, the
small stylelint amendment, and SCSS support when the site has SCSS files.

Seeding stays for sites because the files are visible, they pin the site's
rules until the site chooses to change them, they work in editors and in
tools run outside the add-on, and SCSS support works by editing a config the
project owns.

In contrib mode nothing is seeded unless the maintainer asks (ADR-001). A
module uses its own config if it has one and the defaults above if not.

### The add-on keeps a record of what it seeded

Seeded files carry no `#ddev-generated` marker. Several are strict JSON and
cannot hold one, and a marker line would make them differ from upstream.

Instead the installer keeps a record under `.ddev/`. For each seeded file it
stores two checksums: one of the upstream source at the time of seeding, and
one of the file as the installer wrote it, amendments included. From these
the add-on can tell three cases apart:

- the file is untouched and upstream has not changed;
- the file is untouched and upstream has changed;
- the user has edited the file.

### Seeded files are never replaced without consent

- When a tool runs and upstream has changed since a file was seeded, the tool
  prints a one-line notice naming a review command. The notice appears once
  per upstream change, and only in an interactive terminal.
- The review command (name to be settled in ADR-007) shows the difference for
  each file. For an untouched file it offers to update and asks first. For an
  edited file it shows the difference and leaves the file alone. An accepted
  update re-applies the add-on's amendments, including SCSS support.
- Re-running the installer uses the same record. Untouched and current files
  cause no prompt. Untouched and outdated files are offered an update. Edited
  files are kept. A non-interactive install replaces nothing and prints a
  notice.
- Removing the add-on leaves seeded files in place and lists them. A site may
  have committed them and may use them in its own pipeline.

### The sync automation shrinks

The upstream sync only maintains the bundled offline fallback: the three
templates files and the script cspell needs. It should merge on its own when
the tests pass, so staying current does not wait on a maintainer.

## Rationale

The goal is defaults that match what Drupal.org CI uses, with as little
maintainer work as possible. Fetching the templates' files and reading core's
files in place both follow upstream with no release and no user action.
Shipped copies reach only the users who update the add-on, and most rarely
do.

Using one sourcing scheme for both modes means one mechanism to maintain and
explain.

The record gives what a `#ddev-generated` marker would give, which is knowing
whether a file is still as the add-on wrote it, without putting anything in
the files. It also turns today's "replace, skip or abort" prompt on every
re-install into a prompt only when there is something to decide.

## Consequences

- A run that uses defaults can change behavior within a day of an upstream
  change, with no review step. This matches CI. Sites with seeded configs are
  not affected until they accept an update.
- Runs on defaults use the network to refresh the cache, with short timeouts
  and an offline fallback.
- The cache lives in ddev-module-developer's storage volume, which the
  variants ADR must cover.
- eslint, stylelint and prettier run with core's configs but with tools
  installed outside core. Core pins exact tool versions, so results can differ
  slightly from CI. Where the tools are installed, and what happens to
  ddev-module-developer's `core-js-install`, belongs in ADR-002.
- Site configs seeded from the installed core can differ from what 1.x
  seeded, which came from core 11.x at the last sync.
- Sites upgrading from 1.x have root configs with no record. They are treated
  as edited by the user: kept, never offered an overwrite.
- Unlike the DDEV marker convention, removal does not delete seeded files.
- ddev-module-developer's test fixtures written against its hand-written
  configs (for example `clean_module/js/good.js`) fail against core's configs
  and need recalibrating.
