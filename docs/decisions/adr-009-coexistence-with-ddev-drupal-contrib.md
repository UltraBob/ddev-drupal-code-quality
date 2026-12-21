# ADR-009: Coexistence with ddev-drupal-contrib

**Date:** 2026-08-18
**Revised:** 2026-12-21
**Status:** Accepted
**Review-order:** 9 of 11 (references ADR-001, ADR-007)

**Context:** `ddev/ddev-drupal-contrib` is the DDEV project's add-on for
contrib module development. Version 1.2.3 ships 11 commands. Six have the
same names as commands in the merged add-on: `phpcs`, `phpcbf`, `phpstan`,
`eslint`, `stylelint` and `phpunit`. Five do not: `nightwatch`, `poser`,
`symlink-project`, `expand-composer-json` and `core-version`.

The two add-ons assume different project layouts. ddev-drupal-contrib puts
the module at the project root, scaffolds Drupal around it, and links the
module into the site with `symlink-project`. The merged add-on works on a
Drupal site with modules inside it, and treats a module directory as contrib
when it is its own git checkout with a Drupal.org `.gitlab-ci.yml` (ADR-001).
The project root is never a contrib module.

## Decision

The two add-ons coexist as separate projects. Neither depends on the other,
and the merged add-on builds no compatibility layer. Convergence is a goal
only if ddev-drupal-contrib's maintainers want it.

### One project cannot have both

Both add-ons mark their command files as DDEV-generated, so DDEV replaces
them without asking. Installing the merged add-on into a project that has
ddev-drupal-contrib silently replaces the six shared commands, and DDEV then
lists both add-ons as installed. Removing ddev-drupal-contrib afterwards
deletes the six shared commands, which by then are the merged add-on's, and
DDEV still lists the merged add-on as installed. Both steps were tried in a
throwaway project with ddev-drupal-contrib 1.2.3 and DDEV v1.25.6.

The merged add-on's installer therefore checks for ddev-drupal-contrib
before it changes anything. If it finds `.ddev/config.contrib.yaml` or a
command file that names ddev-drupal-contrib as its source, it stops with a
message that the two cannot share a project and gives the command that
removes ddev-drupal-contrib. There is no override, because there is no
working state with both.

The check runs one way only. Installing ddev-drupal-contrib over the merged
add-on is outside this add-on's control; the README warns about it.

### What the README says

The line recommending ddev-drupal-contrib for all contrib work is replaced,
when 2.0 ships, by a short comparison:

- **Use ddev-drupal-contrib** when the module is the project root, or when
  the module has Nightwatch tests to run locally. The merged add-on does
  neither in 2.0.
- **Use the merged add-on** to work on one or more modules inside a Drupal
  site, with results that match Drupal.org CI, including its other core and
  PHP versions.

## Rationale

ddev-drupal-contrib is maintained and suits people whose project is a single
module. The merged add-on makes a different choice: a full site, tools run
from the module's directory, no linking step, and several modules at once.
Neither replaces the other, and a user should be able to tell which one fits
from a few lines of README.

Leaving the collision to the user was the earlier position. Trying it showed
that the user is never told: the install succeeds, both add-ons are listed,
and removing one breaks the other without a message. A check that stops the install is a few lines, and it turns a
confusing mixed state into one clear message.

## Consequences

- The installer gains one check and one message. It has to be kept in step
  if ddev-drupal-contrib renames its config file or changes its command
  header.
- A project using ddev-drupal-contrib's layout cannot switch to the merged
  add-on by swapping add-ons. It has to become a site with the module inside
  it. The migration notes say so.
- Nightwatch tests are a reason to stay with ddev-drupal-contrib until the
  merged add-on can run them (ADR-007).
- If ddev-drupal-contrib later wants to converge, nothing here prevents it.
