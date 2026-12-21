# ADR-008: IDE integration and host shims

**Date:** 2026-08-18
**Revised:** 2026-12-21
**Status:** Accepted
**Review-order:** 8 of 11 (references ADR-001, ADR-002, ADR-004, ADR-005)

## What a shim is

A shim is a small script on the developer's own machine that has the same
name as a tool, such as `phpcs`, and stands in for it. It contains no copy
of the tool. When something runs the shim, the shim passes the call into the
project's DDEV container, where the real tool runs, and hands the result
back.

Shims exist for IDEs. An IDE extension that checks PHP as you type is
configured with the path to a `phpcs` program and expects to run it on the
host. Most developers using DDEV have no such program on the host, or have a
different version from their colleagues. Pointing the extension at the shim
lets the IDE use the container's tool without knowing a container is
involved.

A shim does three things:

1. Finds the DDEV project and the `ddev` program, even when the IDE was
   started with a minimal environment.
2. Runs the matching `ddev` command with the arguments and input the IDE
   gave it.
3. Returns the tool's output and exit code unchanged.

The shims live in `.ddev/drupal-code-quality/tooling/bin`. They are not
meant for typing at a terminal; `ddev phpcs` is the command for that.

## Context

ddev-drupal-code-quality lets an IDE on the host use the project's code
quality tools. ddev-module-developer has no IDE integration.

Not every tool an IDE uses goes through a shim. There are two paths today:

| Tool in the IDE | How it runs |
|--------------------|-------------|
| PHP syntax check, `phpcs`, `phpcbf`, `phpstan` | Through a shim |
| ESLint, Stylelint, Prettier | Not through a shim. The IDE extension loads the Node package from the project on the host and runs it there, with one config set for the whole workspace. These extensions take the path to a package, not to a program, so a script cannot stand in for it |

Shim files for `eslint`, `stylelint` and `prettier` do exist, for IDEs or
scripts that can call a program by path. The VS Code extensions the
installer configures do not use them.

The installer offers to write VS Code and VSCodium settings for both paths.

Three decisions since the first draft change this picture. Mode is detected
for each run from the file being checked (ADR-001). Tools come from the
container image, and installing them into the project is optional and off by
default (ADR-002). The host-path alias was dropped (ADR-004).

## Decision

IDE integration is kept, at its present scope. It is a low priority for
2.0: nothing is built to extend it.

### A shim is the command, run on that file

A shim adds no behavior of its own. Calling the `phpcs` shim on a file gives
what `ddev phpcs` gives on that file: the same mode, the same config, the
same result.

- Mode is detected from the file's path. IDEs that send a file's text on
  standard input also send its path, and that path is the target.
- Paths are translated by the one mechanism every command uses (ADR-004).
  There is no alias and no shim-only translation.
- Output on the standard stream is only what the tool prints. Warnings from
  the add-on, including the environment warnings contrib mode brings
  (ADR-005), go to the error stream and never wait for an answer.
- If a shim call is slow in contrib mode, the command is made faster. Shims
  get no shortcut that would make them differ from the command line.

No shims are added for the commands 2.0 brings in, such as `phpunit`,
`rector` and `variants`. IDEs do not call them.

### What matches the command line, and what does not

| Tool in the IDE | In site code | In a contrib module |
|--------------------|--------------|---------------------|
| `phpcs`, `phpcbf`, PHP syntax | Matches | Matches |
| `phpstan` | Matches when the IDE's config file is the site's `phpstan.neon` | Does not follow contrib mode: the IDE names the config file itself |
| ESLint, Stylelint, Prettier | Matches when the project-level Node install is present | Does not follow contrib mode: one config for the workspace |

For a contrib module, the command line is the reference for everything
except `phpcs`. The documentation says so.

### The IDE settings step follows the Node install

ESLint, Stylelint and Prettier in an IDE need the project-level Node
install from ADR-002, which a default install skips.

- The PHP settings are always offered.
- The ESLint, Stylelint and Prettier settings are written only when the
  project-level Node install is present. Otherwise the installer says in one
  line that JavaScript and CSS checking in the IDE needs that install, and
  how to add it.
- The cost of skipping the Node install is stated where the choice is made
  (ADR-002), not discovered later in the IDE.

### Finding `ddev`

`ddev-run`, which the shims call, looks for `ddev` in Homebrew's directories
and `~/.ddev/bin` when it is not on `PATH`. An IDE started from the macOS
Dock gets a minimal `PATH` without Homebrew, and the failure gives no hint
of the cause.

## Rationale

Many developers have no PHP or phpcs on the host, and those who do have
whatever version they installed. Shims put everyone on the container's
tools, so two people on a project see the same problems in the same file.

An IDE that disagrees with the command line is worse than no integration.
Making a shim nothing more than the command keeps the two from drifting, and
leaves no second set of behavior to build and test for IDEs.

The Node tools cannot be handled the same way without building a
container-backed path for three IDE extensions that expect a package on
the host. That is not worth doing while IDE integration is a low
priority. Saying plainly what works is the cheaper and more honest course,
and tying the settings to the Node install keeps a default install from
shipping settings that point at packages that are not there.

## Consequences

- A default 2.0 install gives PHP checking in the IDE and no JavaScript
  or CSS checking. Projects that want it choose the project-level Node
  install.
- In a contrib module, only `phpcs` in the IDE matches Drupal.org CI.
- ddev-module-developer 0.3.1 already meets the rule about output: its
  environment warnings are printed only by `checks` and `checks-fixes`, and
  its `phpcs`, `phpcbf` and `phpstan` commands print nothing of their own to
  the standard stream and do not prompt. This is from reading the commands,
  not from running them under an IDE. New code has to keep to it.
- Shims depend on `ddev` being reachable. The search covers the common macOS
  case; other platforms may need the same.
- Support for other IDEs, PhpStorm first, stays an open request and is
  not part of 2.0.

## Not verified

- That the VS Code `phpcs` extension's calls carry enough for mode detection
  in every case. It sends the file's path with the text today; this has not
  been tried against a contrib module.
- How much slower a shim call is in contrib mode.
