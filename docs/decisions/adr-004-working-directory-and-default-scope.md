# ADR-004: Working directory and default scope

**Date:** 2026-08-18
**Revised:** 2026-12-16
**Status:** Proposed (revised after review on PR #73 and ddev-module-developer 0.3.x)
**Review-order:** 4 of 10 (references ADR-001)

**Context:** ddev-module-developer uses `HostWorkingDir: true` on all of its
commands; ddev-drupal-code-quality uses it on none. The merged add-on needs
consistent behavior for the current directory and a rule for what to check
when no paths are passed.

ADR-001 defines contrib mode and custom mode and says which one a run is in.
This ADR defines the mechanics: what a run covers by default, where the list
of a site's custom code comes from, how the wrappers behave in each mode, and
how paths from the host are understood inside the container.

The previous version of this ADR also adopted a host-path alias from PR #21.
That is dropped; see below.

## Decision

### Every command runs from the user's directory

`HostWorkingDir: true` on every command. A command run from a module
directory starts in that directory inside the container.

### What a run covers when no path is given

The mode rules are in ADR-001. The scope rules are:

- **At the project root:** the custom part covers the site's custom code
  directories (next section). Each contrib module found gets its own pass.
- **Anywhere else:** the run covers the current directory. Inside a contrib
  module that is the module, in contrib mode. Outside one it is a custom-mode
  pass over the current directory, plus a pass for each contrib module found
  beneath it.

Default paths are added only when no path argument is given and the tool is
not reading from standard input. Editors lint an unsaved buffer by piping it
in with `--stdin-path`, which carries no path argument. Without that
exception, every keystroke would trigger a scan of the whole project.

### The custom code directories are one project-level setting

Which directories hold a site's custom code is a fact about the project, not
a rule for any one tool. It is stored once:

- The default is the standard custom code directories under the docroot,
  computed from DDEV's docroot when a tool runs. A standard site stores
  nothing.
- A project that differs sets the list in the add-on's settings file,
  `.ddev/drupal-code-quality.settings.yaml`:

      custom_code_directories:
        - web/modules/custom
        - web/themes/custom
        - web/libraries/ourlib

  The installer detects likely directories, shows them, and writes the
  setting only when the list differs from the default.
- In a custom-mode run at the project root, the wrapper passes these
  directories to the tool as path arguments. Every tool gets the same list.
- One exception: the seeded `phpstan.neon` also gets the list written into
  its `paths` at install, so editors that run PHPStan on the whole project
  work without the add-on. A project that changes the list later updates
  `phpstan.neon` too if it wants its editor to follow.

This replaces per-tool path lists baked into the seeded configs.

### The settings file

`.ddev/drupal-code-quality.settings.yaml` holds the add-on's project
settings: this list, and the `checks` default options (ADR-007). It is a
plain YAML file that belongs to the project and is committed with it. The
add-on reads it with `yq` each time a command runs. `yq` version 4 is in
DDEV's web image at the add-on's minimum DDEV version, v1.24.10, and at
v1.25.6 (checked by running it in both images). It does not exist until
a project has a setting that differs from the defaults, and the add-on never
overwrites it on update or deletes it on removal. That is why it sits beside
the add-on's own directory and not inside it.

An environment file (`.ddev/.env.web.drupal-code-quality`) was the first
choice and was dropped. It cannot hold a list except as a comma-separated
string, a change to it needs `ddev restart`, and DDEV only reads such files
from v1.25.4.

### What the wrappers do in each mode

- **Custom mode: thin.** The tool finds its config the way it normally does,
  by walking up from the current directory, which reaches the site configs at
  the project root. The wrapper adds the default paths and nothing else. If
  the project has no config for a tool, the wrapper names the default
  explicitly and warns (ADR-001, ADR-003).
- **Contrib mode: CI parity.** The wrapper names the config explicitly: the
  module's own if it has one, otherwise the default CI would use (ADR-003).
  It does this so the site's root configs are not picked up by the tool's
  upward search. It also applies the module's CI variables (ADR-005).

The first version of this ADR said the wrapper's job is plumbing, not
different semantics. That still holds for custom mode. Contrib mode
deliberately carries more, because reproducing the pipeline is its purpose.

### One path translation mechanism, no host-path alias

Editors and scripts pass file paths as they appear on the host. Inside the
container the same files are under `/var/www/html`. The merged add-on has one
shared translation step, used by every command, that combines both add-ons'
methods: an exact match on the host project path first, and
ddev-module-developer's suffix matching as the fallback.

The host-path alias from PR #21 is not adopted. It would have created a link
inside the container so host paths resolve without translation. Its only
benefit was simpler wrapper code. It was never tested on Linux or Windows, it
needs elevated permissions in the container, and the translation step had to
stay as a fallback regardless. PR #21 is closed. Two of its independent
pieces are still wanted and are absorbed into the 2.x work: the simpler
`checks` and `checks-full` scope handling, and the clearer error messages
when a config is missing.

## Prerequisites

These must land before or alongside `HostWorkingDir` enablement:

1. **Fix how `checks` and `checks-full` find the tool commands.** They
   resolve them relative to the project root. Run from any other directory,
   every check would report as skipped and the run would pass.
   ddev-module-developer's approach is the fix.
2. **Anchor default scopes to the project root.** Relative defaults would
   otherwise resolve against the current directory.
3. **Anchor `dcq-reports/` to the project root** so reports land in one place
   wherever the command is run.

## Rationale

Every tool the add-on wraps works from the current directory and searches
upward for its config. Starting in the user's directory gives that behavior
with no extra code, and for a site it is all that is needed.

The project-root default keeps what `ddev phpcs` has always meant for site
developers. Storing the custom code directories once means adding a directory
is one edit that every tool follows, and the seeded configs no longer need
their paths rewritten at install to match the docroot.

One translation mechanism is less to build, test, and maintain than a
translation mechanism plus an alias.

## Consequences

- All commands gain `HostWorkingDir: true`.
- The add-on has a settings file of its own to document and to parse. A
  file `yq` cannot read stops the run with a message naming the file; it is
  never treated as empty.
- A change to the settings takes effect on the next run, with no restart.
- The settings file adds no DDEV version requirement.
- Site configs seeded by 2.0 no longer contain path lists for phpcs. Sites
  upgrading from 1.x keep their existing configs, paths included; a path
  argument from the wrapper takes precedence over them.
- `--custom` and `--contrib` (ADR-001) and any other add-on flags must be
  removed from the arguments before the tool is called.
- The `--stdin-path` exception must be covered by tests, since getting it
  wrong makes editors scan the whole project.
- Open: in a project whose `composer_root` is not the project root, the
  configs and `vendor/` live at the composer root. How default scope and
  config lookup work in that layout is not yet decided.
