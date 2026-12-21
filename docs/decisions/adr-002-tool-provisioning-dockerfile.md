# ADR-002: Tool provisioning via Dockerfile

**Date:** 2026-08-18
**Revised:** 2026-12-16
**Status:** Accepted (approach approved on PR #71; revised to add where Node tools come from)
**Review-order:** 2 of 10 (no dependencies)

**Context:** ddev-module-developer provisions tools via `web-build/Dockerfile`
using `COMPOSER_HOME` isolation so binaries land in the container but not in the
project. ddev-drupal-code-quality provisions via project vendor
(`drupal/core-dev`, npm/yarn), which means tools follow the site into its
`composer.json` and `package.json`. Both approaches have tradeoffs.

Dockerfiles handle system-level provisioning well but do not compose across
add-ons as cleanly as composer resolves application-level dependencies.
Composer gives proper version resolution and lockfiles but requires every
project to carry the tools in its own dependency tree.

## Decision

Layer the two approaches. The Dockerfile is the floor; project-level
composer/npm is an optional ceiling.

**Dockerfile floor:** the add-on's own Dockerfile in `web-build/` (named
`Dockerfile.<add-on name>`, as ddev-module-developer 0.3.x already does, so it
sits alongside other add-ons' files) installs all code quality binaries. PHP
tools go into an isolated `COMPOSER_HOME` directory and are symlinked to
`/usr/local/bin/`. Node tools go into a directory in the image, outside the
project. Version constraints match what `drupal/core-dev` and Drupal
core's `package.json` use (caret ranges), so container tools float the same way
Drupal.org CI does. Tools are available at container build time, independent of
project vendor state.

**Optional project-level install:** The installer offers to add tools to the
project's `composer.json` and `package.json`. This is opt-in, not default.
Three cases make it worth doing:

1. **Mixed-tooling teams.** If some developers use DDEV and others run tools
   natively (Lando, bare metal, another container setup), the container versions
   and native versions will drift. Project-level lockfiles keep everyone on the
   same versions regardless of how they run the tools.
2. **Version pinning.** If an upstream tool release flags new issues and the team
   is not ready to fix them, pinning an older version in `composer.json` holds
   it steady while the container keeps updating.
3. **JavaScript and CSS checking in an IDE.** IDE extensions for
   ESLint, Stylelint and Prettier load those packages from the project on
   the host. They cannot use the tools in the container (ADR-008). Without a
   project-level Node install, those extensions have nothing to run.

For a team that is all-DDEV, happy with upstream's version ranges, and not
using those IDE extensions, there is no reason to install tools into the
project.

Because skipping is the default, the installer's question has to say what
skipping costs. It names all three: versions follow the container and can
differ from a colleague's native tools, a tool cannot be held at an older
version, and ESLint, Stylelint and Prettier will not work inside an IDE.
The same text appears in a non-interactive install's output when the
install is skipped.

**Vendor-wins precedence** is unchanged. When project vendor binaries exist,
they take priority over the container-global install:

1. Project vendor binary (e.g. `vendor/bin/phpcs`)
2. Container-global binary (installed by Dockerfile)

This includes the isolated `phpcompat` install (phpcs 3.x, separate from the
main phpcs) and `phpunit` from ddev-module-developer's Dockerfile.

ddev-module-developer 0.3.x adds a tier above these when a tool runs against
one of its CI-style builds: the build's own binaries come first. That belongs
to the variants ADR.

**Node tools never come from Drupal core's `node_modules`.** The order for
eslint, stylelint, prettier and cspell is:

1. The project root's `node_modules`, if the project opted in to a
   project-level install.
2. The container's copy.

`web/core/node_modules` is not installed into, not searched, and not checked
for. ddev-module-developer's `core-js-install` command is removed. Core's
`node_modules` is an internal detail of core, and depending on it ties the
add-on to how core builds its own assets.

The config files still come from core (ADR-003). Core's eslint and stylelint
configs load shared rule sets by package name, and the tools look for those
packages next to the config file, so the wrappers tell each tool where the
packages are. This was tested with core 11.x's config files, eslint 8.57 and
stylelint 17, with no `node_modules` under `web/core`:

- eslint: set `NODE_PATH` to the tools' `node_modules` and pass
  `--resolve-plugins-relative-to`.
- stylelint: pass `--config-basedir`.
- prettier: nothing needed.

With the tools at the project root, eslint needs only
`--resolve-plugins-relative-to` and stylelint needs nothing.

**SCSS support** needs the SCSS rules package installed in the same place as
stylelint. The container image includes it, so a site with SCSS files needs
no project-level install for it.

**Host-side shims** are unaffected. They already check for a binary and fall
back. Today the fallback is a dead end because nothing exists in the container
beyond what the project installs. With a Dockerfile floor, the fallback always
resolves. Shim logic does not change.

## Rationale

Each package manager does what it is good at. The Dockerfile handles "I just
want tools to work" (system-level provisioning). Composer and npm handle "I
need specific versions across my team" (application-level dependency
resolution). Most users never need the second layer.

The installer simplification follows from making the dependency prompts
optional. The current flow has mandatory prompts for `drupal/core-dev`, npm/yarn
toolchain selection, corepack handling, and the synthesised root `package.json`.
All of that becomes a single opt-in question. The edge-case handling around
those prompts is a large share of the installer's complexity.

## Consequences

- Container rebuild required. Existing installs need `ddev restart`. The 2.0
  release notes must say so prominently.
- The installer's dependency prompts go from required to optional, defaulting
  to skip. Users who need project-level installs opt in explicitly.
- A default install has no JavaScript or CSS checking in an IDE. The
  installer says so when it asks, and ADR-008 covers what the IDE settings
  step does in that case.
- Image size increases by the footprint of the globally installed tools.
- The container's Node tools follow the version ranges in core's
  `package.json`, not the exact versions in core's lockfile that CI installs.
  Lint results can differ slightly from CI. A maintainer who needs exact
  versions pins them with a project-level install. Whether the CI-style
  builds give exact versions is for the variants ADR.
- Existing ddev-module-developer users who ran `core-js-install` have a
  `web/core/node_modules` the merged add-on ignores. The migration notes
  should say it can be deleted.
- Dockerfile composition across add-ons is a known limitation. Code quality
  tools rarely conflict with what other add-ons install (database drivers,
  system libraries), but two add-ons installing the same binary at the same
  path would collide. DDEV's `Dockerfile.*` naming keeps the files separate.
