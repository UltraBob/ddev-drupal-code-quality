# ADR-005: CI variable surface

**Date:** 2026-08-18
**Revised:** 2026-12-16
**Status:** Accepted (revised after review on PR #74 and ddev-module-developer 0.3.x)
**Review-order:** 5 of 10 (references ADR-001)

**Context:** Drupal.org's GitLab CI templates are controlled by variables in a
module's `.gitlab-ci.yml`: which jobs to skip, which may fail, what extra
options each tool gets, which test variants to run. ddev-drupal-code-quality
reads none of them.

The first version of this ADR adopted `SKIP_*` and `_*_ALLOW_FAILURE` from
ddev-module-developer and gated them on a presence check. Since then
ddev-module-developer 0.3.x has gone much further and resolves these variables
the way GitLab itself does. On PR #74 Martin stated the goal plainly: local
behavior should always match GitLab CI.

ADR-001 now defines contrib mode and custom mode. That replaces the presence
check: the variables matter in contrib mode and nowhere else.

## Decision

### CI variables are read in contrib mode only

In contrib mode the wrapper reads the `.gitlab-ci.yml` at the contrib module
root, which is the same file that makes the directory a contrib module
(ADR-001).

In custom mode no CI variables are read. A `.gitlab-ci.yml` at the project
root is never read, whatever it contains. A site's pipeline file is usually
about deployment, and settings in it must not quietly switch off local checks.

### In contrib mode, resolve variables as GitLab does

Adopt ddev-module-developer 0.3.x's resolution as it stands:

- A value set on a variant job wins over one on the plain job, which wins over
  top-level `variables:`. When the module's file sets nothing, the template's
  own default applies, taken from the templates version the module uses.
- `$VAR` references are expanded.
- A variable set to an empty string counts as set.

The variables covered are the ones 0.3.x reads:

- `SKIP_*` for each job.
- `_*_ALLOW_FAILURE` per tool, and `_ALL_VALIDATE_ALLOW_FAILURE`.
- Per-tool options such as `_PHPCS_EXTRA`, `_PHPSTAN_LEVEL`, `_ESLINT_EXTRA`,
  `_STYLELINT_EXTRA`, the `_CSPELL_*` set, and the PHPUnit selection
  variables.
- `OPT_IN_TEST_*` for test variants (covered by the variants ADR).
- The templates version (`_CURL_TEMPLATES_REF` and the `include:` ref;
  covered by ADR-003).

### `checks` follows CI's skip and allow-failure rules in contrib mode

- A job skipped in CI by `SKIP_*` is skipped in `checks`.
- A job that CI allows to fail is shown as a warning when it fails, and does
  not fail the run. By the templates' defaults that is phpcs, phpstan, eslint,
  stylelint, and cspell. Composer lint and PHPUnit fail the run.
- `--strict` turns those default-allowed failures into real failures. It does
  not override a job the module's own file explicitly allows to fail.
- The summary states how many checks failed but were allowed to, so a zero
  exit code is not mistaken for a clean result.

### Individual tool commands keep the tool's own exit code

In contrib mode a single tool such as `ddev phpcs` applies its own option
variables (`_PHPCS_EXTRA` and so on), so it runs the way the CI job runs. It
does not apply `SKIP_*` or allow-failure: it runs when asked and exits with
the tool's result.

### Custom mode is unchanged

In custom mode a failed check fails the run, as in 1.x. Sites use the exit
code of `ddev checks` in git hooks and their own pipelines.

When one run has a custom part and contrib parts (ADR-001), each part follows
its own rule, and the summary marks contrib failures as "allowed to fail in
CI".

## Rationale

A contrib maintainer's question is "will this pass on drupal.org?". The only
honest local answer follows the same variables with the same precedence as
the pipeline. ddev-module-developer 0.3.x already does this and has tests for
it, so the merged add-on takes that code and its semantics instead of
designing a second reading of the same file.

A site has no drupal.org pipeline to mirror. Reading variables there would add
behavior with no meaning, and treating failures as warnings would silently
change what 1.x users get from `ddev checks`.

Using ADR-001's contrib detection as the gate removes the heuristic the first
version of this ADR needed ("what counts as Drupal template variables being
present"). The test is now one thing, defined once.

## Consequences

- In contrib mode, `ddev checks` exits 0 when only allowed-to-fail jobs fail.
  This matches CI and differs from custom mode. The summary and the docs must
  make it obvious, and `--strict` is the answer for people who want a failing
  exit code.
- Differences from ddev-module-developer 0.3.x:
  - 0.3.x looks for a `.gitlab-ci.yml` by walking up as far as the project
    root, and uses the project root's file when the module has none. Before
    0.3.x the project root's file was the only one read, so some existing
    ddev-module-developer users may keep their settings there. Here only the
    contrib module root's file is read, and those users need to move their
    settings into the module's file. The migration notes must say so.
    Reading a project-root file could be allowed later, for example when it
    includes the Drupal templates, if there is a real need.
  - 0.3.x applies the templates' defaults to a module that has no
    `.gitlab-ci.yml`. Here such a module is not in contrib mode, so it gets
    custom-mode behavior until the file is added. The contrib setup command
    (ADR-001) adds it.
- Reading the file needs `yq` in the web container (ADR-002).
- `--strict` has no effect in custom mode.
- New variables added to the templates upstream need matching support here to
  keep parity. The upstream sync automation should flag changes to the
  templates' variable files.
