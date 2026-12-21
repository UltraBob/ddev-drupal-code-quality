# ADR-007: Command surface, aliases, and metadata

**Date:** 2026-08-18
**Revised:** 2026-12-16
**Status:** Accepted
**Review-order:** 7 of 10 (references ADR-001, ADR-002, ADR-003, ADR-005)

**Context:** The two add-ons overlap on eight commands with different names
or behaviors. ddev-drupal-code-quality has 15 commands, none with DDEV
metadata headers. ddev-module-developer 0.3.x has 16, all with metadata.

Since the first draft of this ADR, ddev-module-developer's `checks` has grown
to run PHPUnit and CI-style variant builds, and it has gained `composer-lint`
and `variants`. The other revised ADRs also introduce two new commands and
remove one.

## Decision

### Naming rule

Where two commands do the same job under different names,
ddev-drupal-code-quality's name is the main one and ddev-module-developer's
becomes an alias, because existing users type those names daily. The one
exception is the Composer check, where ddev-module-developer's name matches
the CI job.

### Command table

| Command | What it does | Origin |
|---------|--------------|--------|
| `checks` | Runs the checks for the target, in CI's job order. Scope is set by options (below) | merged |
| `checks-full` | Synonym for `checks --ci` | ddev-drupal-code-quality |
| `checks-fix` | Runs all the fixers. `checks-fixes` is an alias | ddev-module-developer, renamed |
| `composer-lint` | Runs CI's Composer lint job. `composer-validate` is an alias | ddev-module-developer |
| `php-parallel-lint` | PHP syntax check. `parallel-lint` is an alias | ddev-drupal-code-quality |
| `phpcs` `phpcbf` `phpstan` `eslint` `stylelint` `prettier` `cspell` | One tool each | both |
| `eslint-fix` `prettier-fix` `stylelint-fix` | One fixer each. No `--preview` (ADR-006) | ddev-drupal-code-quality |
| `cspell-suggest` | Interactive review of unknown words | ddev-drupal-code-quality |
| `phpunit` `rector` `phpmd` `phpcompat` | Adopted as they are | ddev-module-developer |
| `variants` | Builds and runs CI's test variants (variants ADR) | ddev-module-developer |
| `contrib-setup` | Prepares a module directory for contrib mode (ADR-001) | new |
| `checks-config` | Seeds and reviews a site's config files (ADR-003) | new |

Removed: `core-js-install` (ADR-002).

### `checks` has one fast default and options to widen it

`ddev checks` with no options runs lint and static analysis: Composer lint
(which includes the PHP syntax check, as CI's job does), phpcs, phpstan,
eslint, stylelint, prettier and cspell. In
contrib mode this is CI's validate stage. It runs no tests.

| Option | Effect |
|--------|--------|
| `--tests` | Adds PHPUnit, using ddev-module-developer's runner |
| `--variants[=names]` | Adds the module's opted-in CI variants. With names, runs those variants whether or not the module opts in |
| `--fresh-current` | Runs the version-dependent checks against a fresh build of the module's current variant (variants ADR) |
| `--ci` | Everything the Drupal.org template pipeline runs for a project that has every test type (below) |
| `--bonus` | Adds checks CI does not run: phpmd and phpcompat |
| `--strict` | In contrib mode, fails on jobs CI allows to fail by default (ADR-005) |
| `--custom` `--contrib` | Narrows a run to one kind of code (ADR-001) |
| `--fast` | Runs the default set only, ignoring the project's `checks_options` (below) |

`--ci` means the same thing in both modes: the jobs the Drupal.org GitLab CI
template runs by default for a project that has every test type. That is the
default checks plus PHPUnit for every test type the code has. In contrib mode
the module's `.gitlab-ci.yml` adjusts this as it does in CI, including its
opted-in variants. In custom mode there is no `.gitlab-ci.yml`, so the
template's defaults apply and no variants run. A test job runs only when its
tests exist, as in CI.

Variants run only when the run's target is inside a contrib module, and only
with `--ci` or `--variants`. A run started anywhere else, such as the project
root of a site, runs no variants in 2.0, including for contrib modules it
finds; the summary says so. Variants on a site run are left for after 2.0.
A build that `checks` has to make is deleted with its database when the run
ends; a build made with `ddev variants build` is kept (variants ADR).

CI's pipeline also has Nightwatch jobs. Neither add-on can run Nightwatch
tests, and 2.0 does not add a command for them. When `--ci` finds Nightwatch
tests it says they were not run, the same way it reports FunctionalJavascript
tests when no browser is available.

Two things keep the fast default from being mistaken for a full pipeline run:

- The summary lists what CI would run that this run left out, for example
  "PHPUnit not run; use `--tests` or `--ci`".
- A project setting changes what plain `checks` runs. A maintainer who wants
  tests on every run sets it once.

The setting is `checks_options` in the add-on's settings file,
`.ddev/drupal-code-quality.settings.yaml` (ADR-004). Its value is a list of
option names without the dashes:

    checks_options:
      - tests
      - bonus

The names are those of the options above: `tests`, `variants`,
`fresh-current`, `ci`, `bonus` and `strict`. Plain `checks` then behaves as if those options had been typed.
Options typed on the command line are added to the list. `--fast` ignores the
setting for one run. A name the add-on does not know stops the run with a
message naming it, because a misspelled `tests` that was silently ignored
would look like a passing test run.

`--custom` and `--contrib` are also accepted by the individual tool commands.

### New commands

- **`contrib-setup`**, run in a module directory: adds the standard template
  `.gitlab-ci.yml` if missing, warns if the directory is not a git checkout,
  reports the detected mode, and links to the Drupal.org CI documentation.
  `--with-configs` also copies CI's default tool configs into the module.
- **`checks-config seed`** puts the site config files in place at the project
  root. This is the command named when a run warns that it is using a
  default.
- **`checks-config review`** shows what has changed upstream for each seeded
  file and offers to update the untouched ones, asking first.

### Metadata

Every command gets `## Description:`, `## Usage:`, `## Example:` and
`## ExecRaw:` headers, so it appears with a description in `ddev help`.

## Rationale

Changing a command name someone types every day has a cost that repeats.
Aliases let ddev-module-developer's users keep working and find the main
names at their own pace.

`checks` is the command people run most. Functional and browser tests are
slow, and few people want every test on every run, so the default is the fast
set. Matching GitLab CI is kept where it matters: every check that runs
behaves as CI's does, and `--ci` runs the whole pipeline. One command with
options is simpler to explain than two commands whose difference has to be
remembered. `checks-full` stays as a synonym because it ships today.

`composer-lint` wins over `composer-validate` because it is the CI job's name
and it runs the whole job, not just `composer validate`.

`cspell-suggest` keeps its interactive flow because accepting a word into a
dictionary is a judgment made word by word, and a wrongly accepted typo is
never seen again.

## Consequences

- ddev-module-developer's users see `ddev checks` stop running PHPUnit unless
  they pass `--tests` or `--ci`, or set the project default. This is the main
  behavior change for them and needs to be prominent in the migration guide.
- `checks --ci` does not run Nightwatch tests. It names them as not run. A
  `nightwatch` command is left for after 2.0.
- `checks-full` in ddev-drupal-code-quality 1.x listed `phpunit` and
  `nightwatch` steps but shipped neither command, so both were skipped. In 2.0
  it runs PHPUnit.
- `checks-fixes`, `parallel-lint` and `composer-validate` keep working as
  aliases.
- `core-js-install` is gone. Users who relied on it are covered in ADR-002.
- The wrappers must strip add-on options before calling the tool.
- All commands appear with descriptions in `ddev help`.
