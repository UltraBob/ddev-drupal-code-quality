# ADR-011: CI variants

**Date:** 2026-12-21
**Status:** Proposed
**Review-order:** 11 of 11 (references ADR-001, ADR-002, ADR-003, ADR-004, ADR-005, ADR-007)

**Context:** Drupal.org GitLab CI can test a contrib module against other
versions of Drupal core and PHP than the current one. A module turns these
jobs on with `OPT_IN_TEST_*` variables in its `.gitlab-ci.yml`.

ddev-module-developer 0.3.x reproduces them locally as *variants*. A variant
build is a complete Drupal codebase at the variant's core version, with the
module's dependencies installed and the module's files linked in, as CI's
`composer` job produces. The module's PHPStan and PHPUnit then run against it.

| Variant | What it tests |
|---------|---------------|
| `current` | The module's supported core, in a clean codebase |
| `max-php` | Current core on the newest supported PHP |
| `previous-minor` `previous-major` | Older core |
| `next-minor` `next-major` | Development versions of core |
| `drupal-cms` | The module installed alongside a Drupal CMS site template |

ddev-drupal-code-quality has nothing like this. The first drafts of these
ADRs predate it.

## Decision

The merged add-on adopts variants from ddev-module-developer, with the
changes below.

### What is adopted as it is

- **The `variants` command** and its subcommands: `list`, `build`, `run`,
  `shell`, `copy` and `clean`.
- **Versions come from upstream at run time.** Core and PHP versions for each
  variant are read from the Drupal.org templates' variables files for the
  templates version the module uses. None are written into the add-on.
- **Opting in is CI's own switch.** A module opts in with the `OPT_IN_TEST_*`
  variables in its `.gitlab-ci.yml` (ADR-005). There is no add-on setting
  for it.
- **Storage.** Builds and the upstream cache live in one Docker volume per
  project, outside the project directory, so nothing is synced to the host.
  The volume is named after the merged add-on.
- **Builds contain no Node packages.** They are Composer installs only, which
  fits ADR-002.
- **The database.** A build's tests use a database of their own on the
  project's database server. That server is whatever the project uses, which
  by DDEV's default is MariaDB, where CI uses MySQL 8. The run warns about the
  difference. The add-on never changes a project's database engine.
- **Browser tests.** The add-on ships no browser. FunctionalJavascript tests
  run when a WebDriver is available in the web container, and otherwise are
  skipped with a line saying how many test classes were not run. The
  documentation gets a page on installing
  `ddev/ddev-selenium-standalone-chrome`, including that its version 2 is for
  Drupal 11 and later and version 1 for Drupal 10.
- **PHP versions come from DDEV's web image.** A variant whose PHP version
  the image lacks is reported as unable to run. Today that is
  `previous-major`, which needs PHP 8.1.

### Variants run only for a contrib module, and only when asked for

- Variants apply when the target of a run is inside a contrib module
  (ADR-001). `ddev variants`, `checks --variants` and `checks --fresh-current`
  stop with a one-line explanation anywhere else.
- A run started at a site's project root runs no variants, including for
  contrib modules it finds there. The summary says so.
- Plain `ddev checks` runs no variants. `checks --ci` runs the opted-in ones
  and `checks --variants=<names>` runs the named ones (ADR-007).

ddev-module-developer 0.3.x runs opted-in variants on plain `checks` when
their builds exist.

### A build that `checks` makes is temporary

A build is about 350 MB. A developer with several projects, or several
worktrees of one project, should not collect builds they did not ask to keep.

- When `checks` needs a build that does not exist or is stale, it makes one,
  uses it, and deletes it with its database when the run ends, whether the
  run passed, failed or was interrupted.
- A build made with `ddev variants build` is kept and reused until it goes
  stale or is cleaned. `checks` uses a kept build when one is there and
  leaves it in place.
- `checks` does not ask before building. Asking for `--ci` or `--variants`
  is the request. This also means the run behaves the same with no terminal.

ddev-module-developer 0.3.x asks before building, remembers a "no" for a
week, and keeps every build.

The cost is time: about a minute per variant on a warm Composer cache, on
every run that needs one. A maintainer who tests against a variant
repeatedly builds it once with `ddev variants build`.

### The Drupal CMS variant runs the upstream script

CI's Drupal CMS job runs a script from the Drupal CMS project,
`ci/site-templates-ci-test.sh`, which Drupal CMS marks as part of its
developer-facing API. ddev-module-developer 0.3.x does not run that script.
It carries its own copy of the steps and warns when the upstream script
differs from the copy.

The merged add-on runs the upstream script itself, fetched through the
upstream cache (ADR-003) at the Drupal CMS release CI would use. The script
assumes a CI container that is thrown away afterwards, so the add-on:

- runs it in a disposable copy of the module, because the script's first
  step moves the module's files out of the directory it runs in;
- stops the web server the script starts on port 8888 and leaves running;
- runs one Drupal CMS job at a time, because that port is fixed.

There is no kept build for `drupal-cms`. `ddev variants build drupal-cms`
and `ddev variants shell drupal-cms` go away; `ddev variants run drupal-cms`
does the whole job.

If ddev-module-developer's maintainer knows of a reason this cannot work,
the fallback is his copy of the steps, with the variant reported as "not
run, add-on out of date" whenever the upstream script differs from it.

### Settings

The tuning variables move into the settings file (ADR-004) as plain keys.
The `MODULE_DEVELOPER_*` environment variables are not read.

| ddev-module-developer variable | Settings key | Default |
|--------------------------------|--------------|---------|
| `MODULE_DEVELOPER_UPSTREAM_CACHE_TTL` | `upstream_cache_hours` | 24 |
| `MODULE_DEVELOPER_RUNTESTS_CONCURRENCY` | `test_concurrency` | 4 |
| `MODULE_DEVELOPER_DEV_BUILD_MAX_AGE` | `dev_build_max_age_days` | 7 |
| `MODULE_DEVELOPER_PHPUNIT_APCU` | `phpunit_apcu` | on |
| `MODULE_DEVELOPER_FRESH_CURRENT` | `fresh-current` in `checks_options` (ADR-007) | off |

## Rationale

Variants are the part of CI a maintainer cannot otherwise reproduce without
pushing and waiting. ddev-module-developer's implementation is working and
tested, and most of it is kept unchanged.

The changes all serve one aim: a developer who does not ask for variants
pays nothing for them, in time or in disk. Running them only on request
keeps `checks` fast. Deleting the builds a run made keeps disk use at zero
between runs, in every project and worktree, without a shared store or
deduplication to design and maintain.

Running Drupal CMS's own script removes the one piece of the feature that
would need a change in the add-on each time another project changes a file.
The script is short, and its owners say it can be relied on.

Variants for a site's custom code are left out. A variant build is made
around one module's `composer.json`; custom site code depends on the site's
own dependencies and often has none.

## Consequences

- ddev-module-developer's users see three changes: plain `checks` no longer
  runs variants, `checks` no longer asks before building, and builds made by
  `checks` are gone afterwards. The migration guide covers all three and the
  renamed settings.
- A run with variants takes longer than in ddev-module-developer when no
  kept build exists.
- The volume has a new name. A project that used ddev-module-developer keeps
  its old volume until it is removed by hand; the migration guide gives the
  command.
- A project removed without `ddev delete`, such as a deleted worktree,
  leaves its volume behind. With temporary builds it holds only the small
  upstream cache unless builds were kept on purpose. The documentation says
  how to find and remove such volumes.
- `ddev variants build`, `shell` and `copy` do not apply to `drupal-cms`.
- The remembered-answer mechanism for build prompts is removed.
- Variants on a site run, and identical builds shared across projects, are
  possible later features. Neither is planned for 2.0.

## Not verified

- That deleting a build at the end of a `checks` run works with the existing
  code. The existing `variants clean` does the same deletion, but the change
  has not been tried.
- That the upstream Drupal CMS script runs unmodified in DDEV's web
  container. It has been read, not run there.
