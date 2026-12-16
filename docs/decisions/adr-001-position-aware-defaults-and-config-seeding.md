# ADR-001: Position-aware defaults and config seeding

**Date:** 2026-08-18
**Revised:** 2026-12-16
**Status:** Proposed (revised after review on PR #70 and ddev-module-developer 0.3.x)
**Review-order:** 1 of 10 (no dependencies)
**Supersedes:** The merge proposal's "project-type mode" and "config ownership
and seeding" concepts. No `DCQ_PROJECT_TYPE` variable.

**Context:** The merge of ddev-drupal-code-quality and ddev-module-developer
originally called for a `DCQ_PROJECT_TYPE` mode switch detected at install time,
with 6+ behaviors branching on it. Martin's contrib workflow turns out to use a
full Drupal site with modules at `web/modules/custom/`, not a standalone module
repo. Both workflows share a Drupal site as the project root.

The first version of this ADR concluded that there is no mode at all, only
position. Two things changed that:

- ddev-module-developer 0.3.x reproduces GitLab CI closely for a module: it
  reads the module's `.gitlab-ci.yml` the way GitLab resolves it, follows CI's
  config lookup, and applies CI's allow-failure defaults. That logic is right
  for a contrib module and meaningless for a site's own code.
- On PR #70 Martin asked whether this could be driven by where a tool is run
  instead of by a decision at install.

So there are two sets of rules after all. The choice between them is made in
two places. At install, the user says how they intend to use the project, so
a site works out of the box and a contrib maintainer gets pointed to the right
setup. At run time, each tool run detects which rules apply from the thing
being checked. The install-time answer sets things up; it does not lock
anything in.

## Terms

- **Target:** what a run checks. The path argument if one is given, otherwise
  the current directory.
- **Contrib module root:** a directory that is its own git checkout and has a
  Drupal-templates `.gitlab-ci.yml`.
- **Contrib mode:** the rules for a run whose target is inside a contrib
  module. The goal is the same result drupal.org's GitLab CI gives.
- **Custom mode:** the rules for every other run. The tools run with the
  site's config files and nothing else is added.

## Decision

### Mode is detected by walking up from the target

The target of a run is the path argument if one is given, otherwise the
current directory. The command walks up from the target until it finds a
contrib module root or reaches the project root.

A directory is a contrib module root when both are true:

1. It is its own git checkout (a `.git` directory or file).
2. It has a `.gitlab-ci.yml` that includes the Drupal.org `gitlab_templates`.

If the walk finds one, the run is in contrib mode and that directory is the
module being checked. If the walk reaches the project root first, the run is
in custom mode. The project root itself never counts as a contrib module,
whatever it contains.

There is no mode variable and no override file. To put a module into contrib
mode, make it a git repo and add the standard `.gitlab-ci.yml`, both of which
a contrib module needs anyway.

The git requirement exists so that a contrib module the user does not
maintain, installed normally via Composer, is not picked up and checked as one
of theirs. A module installed from a drupal.org release normally ships its
`.gitlab-ci.yml`, so that file alone is not enough of a signal.

The path argument decides over the current directory, so a module is checked
under the same rules wherever the command is run from. Several paths in one
run that resolve to different modes are refused, with a message to run them
separately.

### A run outside a contrib module covers everything, each part under its own mode

This covers a run at the project root and a run in any directory that is not
inside a contrib module, such as `web/modules/custom/` itself. With no path
argument, the run has up to two kinds of part:

- **The custom part:** one custom-mode pass over the site's custom code, with
  the site's configs. At the project root this is the custom code directories
  (see ADR-004 for how that list is set). Contrib modules found inside those
  directories are left out of this pass.
- **The contrib parts:** one contrib-mode pass for each contrib module found.
  The run looks for contrib module roots in both the custom and the contrib
  directories for modules, themes, and profiles. A module installed normally
  via Composer is not a git checkout, so it is not found.

The output has a section for each part, and the exit code fails if any part
fails. A project with only one part behaves exactly as a single run.

Two flags on `checks` and `checks-full` narrow a run to what the user is
working on. The individual tool commands take them too, so that a single tool
can produce machine-readable output at the project root:

- `--custom` runs only the custom part.
- `--contrib` runs only the contrib parts.

Machine-readable output needs a single part. If a format or report flag is
passed and the run has more than one part, the command stops and asks for
`--custom` or a path.

A run inside a contrib module, or with a path into one, checks only that
module, in contrib mode.

### Custom mode with no site configs

If custom mode runs and the project root has no config for a tool, the wrapper
falls back to the add-on's bundled default for that tool. It prints a warning
that a default is in use and names the command that puts the site configs in
place.

### What each mode does

- **Custom mode:** thin wrappers. The tool runs with the config files at the
  project root, found the way the tool normally finds them.
- **Contrib mode:** CI parity. The wrapper reads the module's `.gitlab-ci.yml`
  as GitLab does (ADR-005), uses the configs CI would use, and does not apply
  the site's root-level configs to the module. Details are in ADR-004 and
  ADR-005.

### The installer asks how the project will be used

Mode is partly an install-time decision. The installer asks what the project
will be used for: checking a full site, contrib modules, or both. The answer
decides what gets set up, so that the common cases work without further steps.
A non-interactive install takes the answer from an environment variable.

- **Site, or both:** offer to seed the site config files at the project root.
- **Contrib, or both:** the post-install message points to the contrib setup
  command, to be run in each module directory.

The answer is not the only thing that decides the mode. It is not saved, and
run-time detection still applies to every tool run. A project set up for a
site can gain a contrib checkout later, and the reverse, without reinstalling.
The installer can also be run again to add the other setup.

### Contrib setup command

A new command, run inside a module directory (name to be settled in ADR-007).
It:

- adds the standard Drupal.org template `.gitlab-ci.yml` if the module has
  none. The file is the unmodified upstream template, so committing it means
  the same thing to GitLab CI and to the add-on. The add-on ships a copy and
  keeps it current with the existing upstream sync automation.
- warns if the directory is not a git checkout.
- reports which mode the module now detects as.
- links to the Drupal.org GitLab CI documentation for the variables and
  options. The add-on does not maintain its own copy of that documentation.
- with an opt-in flag, copies CI's default tool configs into the module for
  maintainers who want to pin or customize them. Without the flag it copies
  none, and the module keeps following CI's defaults.

This replaces the separate contrib seed command in the first version of this
ADR.

## Rationale

Contrib maintainers need local results that match GitLab CI. Site developers
need the tools to run with their own configs and no CI-specific behavior. Both
kinds of code can sit in the same project, so a project-wide switch would be
wrong for one of them. Detecting from the target handles a site, a set of
contrib checkouts, or a mix.

The install-time question stays because setup differs: a site needs config
files at the project root before its first run, and a contrib maintainer needs
to know about the setup command. Asking once at install is simpler than
prompting during tool runs.

A plain run at the project root is the most common way the add-on is used, so
it checks everything the user is responsible for: the site's custom code under
site rules, and each contrib module under CI's rules. The alternative, a
root run that skips contrib modules, would give a contrib-only user a message
and no results. The cost is a loop over modules and a longer run on a project
with many contrib checkouts. `--custom` and `--contrib` keep that under the
user's control.

The detection signal is a file that CI itself requires, so there is nothing
add-on-specific to commit to a module's public repo.

## Consequences

- `DCQ_PROJECT_TYPE`, a stored mode, and a per-module override file are not
  implemented.
- A plain run at the project root starts each tool once for the custom part
  and once per contrib module.
- A module installed from source by Composer (`--prefer-source`, or a project
  configured that way) is a git checkout and will be found as a contrib
  module if it has the Drupal-templates `.gitlab-ci.yml`. `--custom` avoids
  it.
- `--custom` and `--contrib` are add-on flags that the wrappers must strip
  before passing arguments to the tool.
- A site's own module that lives in a separate repo and uses the Drupal
  templates is treated as contrib and checked with CI rules.
- A module with a `.gitlab-ci.yml` that does not use the Drupal templates is
  custom mode.
- Contrib mode does not fall back to the site's root configs. This differs
  from ddev-module-developer 0.3.x, where a site-root config can apply to a
  module.
- If a real need for forcing a mode appears, a command-line flag or a file can
  be added later without breaking this design.
- Open: in a project whose `composer_root` is not the project root, the site
  configs and `vendor/` live at the composer root. Where the installer seeds
  in that layout is not yet decided.
