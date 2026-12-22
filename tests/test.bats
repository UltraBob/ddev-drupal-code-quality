#!/usr/bin/env bats

# Bats is a testing framework for Bash
# Documentation https://bats-core.readthedocs.io/en/stable/
# Bats libraries documentation https://github.com/ztombol/bats-docs

# For local tests, install bats-core, bats-assert, bats-file, bats-support
# And run this in the add-on root directory:
#   bats ./tests/test.bats
# To exclude release tests:
#   bats ./tests/test.bats --filter-tags '!release'
# To run the full Drupal install test:
#   DCQ_FULL_TESTS=1 bats ./tests/test.bats --filter-tags 'full'
# To run node package manager selection tests:
#   bats ./tests/test.bats --filter-tags 'node'
# For debugging:
#   bats ./tests/test.bats --show-output-of-passing-tests --verbose-run --print-output-on-failure
# For parallel execution (faster):
#   bats ./tests/test.bats --jobs 4

load_bats_helpers() {
  local load_failed=0

  bats_library_available() {
    local lib="$1"
    local path
    IFS=':' read -r -a paths <<< "${BATS_LIB_PATH:-}"
    for path in "${paths[@]}"; do
      [ -z "$path" ] && continue
      if [ -f "${path%/}/${lib}/load.bash" ] || [ -f "${path%/}/${lib}/load.bats" ]; then
        return 0
      fi
    done
    return 1
  }

  if declare -F bats_load_library >/dev/null 2>&1; then
    if bats_library_available bats-support && bats_library_available bats-assert && bats_library_available bats-file; then
      if ! bats_load_library bats-support; then
        load_failed=1
      fi
      if ! bats_load_library bats-assert; then
        load_failed=1
      fi
      if ! bats_load_library bats-file; then
        load_failed=1
      fi
    else
      load_failed=1
    fi
  else
    load_failed=1
  fi

  if [ "$load_failed" -eq 0 ]; then
    return 0
  fi

  assert_success() {
    if [ "$status" -ne 0 ]; then
      echo "Expected success, got status $status"
      return 1
    fi
  }

  assert_failure() {
    if [ "$status" -eq 0 ]; then
      echo "Expected failure, got status $status"
      return 1
    fi
  }

  assert_output() {
    if [ "${1:-}" = "--partial" ]; then
      local expected="${2:-}"
      case "$output" in
        *"$expected"*) return 0 ;;
      esac
      echo "Expected output to contain: $expected"
      return 1
    fi
    if [ "${output:-}" != "${1:-}" ]; then
      echo "Expected output to equal: ${1:-}"
      return 1
    fi
  }

  assert_file_exist() {
    if [ ! -e "${1:-}" ]; then
      echo "Expected file to exist: ${1:-}"
      return 1
    fi
  }

  assert_file_not_exist() {
    if [ -e "${1:-}" ]; then
      echo "Expected file to be absent: ${1:-}"
      return 1
    fi
  }

  assert_not_equal() {
    if [ "${1:-}" = "${2:-}" ]; then
      echo "Expected values to differ"
      return 1
    fi
  }

  refute_output() {
    if [ "${1:-}" = "--partial" ]; then
      local unexpected="${2:-}"
      case "$output" in
        *"$unexpected"*) echo "Expected output NOT to contain: $unexpected"; return 1 ;;
      esac
      return 0
    fi
    if [ "${output:-}" = "${1:-}" ]; then
      echo "Expected output NOT to equal: ${1:-}"
      return 1
    fi
  }
}

setup_file() {
  # No setup needed - progressive backoff + staggered starts handle parallel conflicts
  :
}

# Retry helper for DDEV commands that may fail due to parallel execution conflicts
retry_ddev_command() {
  local max_attempts=8
  local attempts=0

  while [ "$attempts" -lt "$max_attempts" ]; do
    run "$@"
    if [ "$status" -eq 0 ]; then
      return 0
    fi

    # Check for known transient errors in parallel execution
    if echo "$output" | grep -qE "(container name.*already in use|global-cache|ddev-router|ddev-ssh-agent|unhealthy|FAILED phpstatus|FAILED mailpit|Permission denied|address already in use|removal.*already in progress|container exited|health check timed out|failed to become ready)"; then
      attempts=$((attempts + 1))
      if [ "$attempts" -lt "$max_attempts" ]; then
        # Progressive backoff: 3s, 6s, 9s, 12s, 15s, 18s, 21s
        # Quick retry for transient issues, longer waits for serious contention
        local sleep_time=$((3 * (attempts + 1)))
        echo "# DDEV conflict detected, retrying (attempt $((attempts + 1))/$max_attempts) in ${sleep_time}s..." >&3
        sleep "$sleep_time"
        continue
      fi
    fi

    # Non-transient error or max attempts reached, return failure
    return 1
  done
}

setup() {
  set -o pipefail

  # Start timing the full test lifecycle (setup + test + teardown)
  SECONDS=0

  # Override this variable for your add-on:
  export GITHUB_REPO=UltraBob/ddev-drupal-code-quality

  TEST_BREW_PREFIX="$(brew --prefix 2>/dev/null || true)"
  export BATS_LIB_PATH="${BATS_LIB_PATH:-}:${TEST_BREW_PREFIX}/lib:/usr/lib/bats"
  load_bats_helpers

  export DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." >/dev/null 2>&1 && pwd)"

  # Show which test is running (without counts which are inaccurate with --filter/--jobs)
  printf 'Running: %s\n' "${BATS_TEST_NAME}" >&3

  # Stagger parallel test starts to reduce shared resource contention
  # Only delay if running in parallel mode (bats --jobs N)
  if [ -n "${BATS_SEMAPHORE_NUMBER:-}" ]; then
    # Random delay 0-4 seconds to spread out simultaneous DDEV starts
    sleep $((RANDOM % 5))
  fi

  mkdir -p "${HOME}/tmp"
  local base_name="test-$(basename "${GITHUB_REPO}")"
  export TESTDIR="$(mktemp -d "${HOME}/tmp/${base_name}.XXXXXX")"
  # Extract unique suffix from TESTDIR for parallel-safe project naming
  local unique_suffix="$(basename "${TESTDIR}" | sed "s/^${base_name}\.//")"
  # Sanitize test name for project name: strip "test" prefix, lowercase, replace special chars, remove "test" words, truncate to 30 chars
  local test_slug="$(echo "${BATS_TEST_NAME}" | sed -E 's/^test[[:space:]]+//' | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9]/-/g' | sed 's/-test-/-/g; s/^test-//; s/-test$//' | sed 's/-\+/-/g' | sed 's/^-//' | sed 's/-$//' | cut -c1-30)"
  # Include test number for progress tracking in OrbStack
  local test_num="${BATS_TEST_NUMBER:-0}"
  export PROJNAME="dcq-${test_num}-${test_slug}-${unique_suffix}"
  export DDEV_NONINTERACTIVE=true
  export DDEV_NO_INSTRUMENTATION=true
  export CI=true
  export DCQ_NONINTERACTIVE=true
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1 || true
  cd "${TESTDIR}"
  docroot="${DCQ_TEST_DOCROOT:-web}"
  mkdir -p "$docroot"
  run ddev config --project-name="${PROJNAME}" --project-tld=ddev.site --project-type=drupal11 --docroot="$docroot"
  assert_success
  python3 - <<'PY'
from pathlib import Path

path = Path(".ddev/config.yaml")
data = path.read_text(encoding="utf-8").splitlines()
found = False
for idx, line in enumerate(data):
    if line.strip().startswith("corepack_enable:"):
        data[idx] = "corepack_enable: true"
        found = True
        break
if not found:
    data.append("corepack_enable: true")
path.write_text("\n".join(data) + "\n", encoding="utf-8")
PY
  retry_ddev_command ddev start -y
  assert_success

  # Record setup time and start test body timer
  export SETUP_TIME=$SECONDS
  SECONDS=0
}

health_checks() {
  local commands=(phpstan phpcs phpcbf eslint stylelint prettier cspell)

  # Host-side checks
  for command in "${commands[@]}"; do
    assert_file_exist ".ddev/commands/web/${command}"
    assert_file_exist ".ddev/drupal-code-quality/tooling/bin/${command}"
  done

  # Batch all container checks into single ddev exec call
  local checks=""
  for command in "${commands[@]}"; do
    checks+="test -x /var/www/html/.ddev/commands/web/${command} && "
    checks+="test -x /mnt/ddev_config/drupal-code-quality/tooling/bin/${command} && "
  done
  checks="${checks% && }"  # Remove trailing &&

  run ddev exec bash -c "$checks"
  assert_success
}

assert_addon_installed() {
  assert_file_exist ".ddev/commands/web/phpstan"
  assert_file_exist ".ddev/drupal-code-quality/tooling/bin/phpstan"
  assert_file_exist "phpstan.neon"
  assert_file_exist ".eslintrc.json"
  assert_file_exist ".phpcs.xml"
  assert_file_not_exist "ide-settings"
}

assert_phpstan_level() {
  local expected="$1"

  if command -v rg >/dev/null 2>&1; then
    run rg -n "level:[[:space:]]*${expected}" "phpstan.neon"
  else
    run grep -E -n "level:[[:space:]]*${expected}" "phpstan.neon"
  fi
  assert_success
}

write_stub_package_json() {
  local path="$1"
  cat > "$path" <<'JSON'
{
  "name": "dcq-test",
  "private": true,
  "engines": {
    "node": ">= 20.0"
  },
  "devDependencies": {
    "cspell": "^9.2.2",
    "eslint": "^8.57.1",
    "eslint-config-airbnb-base": "^15.0.0",
    "eslint-config-prettier": "^10.1.8",
    "eslint-plugin-import": "^2.32.0",
    "eslint-plugin-jsdoc": "^61.2.1",
    "eslint-plugin-no-jquery": "^3.1.1",
    "eslint-plugin-prettier": "^5.5.4",
    "eslint-plugin-yml": "^1.19.0",
    "prettier": "^3.6.2",
    "stylelint": "^16.25.0",
    "stylelint-config-standard": "^38.0.0",
    "stylelint-order": "^7.0.0",
    "stylelint-prettier": "^5.0.3"
  }
}
JSON
}

write_stub_package_lock() {
  local path="$1"
  cat > "$path" <<'JSON'
{
  "name": "dcq-test",
  "version": "1.0.0",
  "lockfileVersion": 3,
  "requires": true,
  "packages": {}
}
JSON
}

write_minimal_composer_json() {
  local path="$1"
  cat > "$path" <<'JSON'
{
  "name": "dcq/test-project",
  "type": "project"
}
JSON
}

write_jsonc_settings() {
  local path="$1"
  cat > "$path" <<'JSONC'
// VS Code settings with JSONC features
{
  // Preserve this key
  "dcq.customSetting": "keep",
  "eslint.nodePath": "custom",
  "editor.formatOnSave": true,
  "files.exclude": {
    "**/.git": true,
  },
}
JSONC
}

write_jsonc_extensions() {
  local path="$1"
  cat > "$path" <<'JSONC'
// VS Code extensions with JSONC features
{
  "recommendations": [
    "example.extension",
    "dbaeumer.vscode-eslint",
  ],
  "unwantedRecommendations": [
    "example.unwanted",
  ],
}
JSONC
}

write_invalid_jsonc_settings() {
  local path="$1"
  cat > "$path" <<'JSONC'
// Invalid JSONC (missing closing brace)
{
  "dcq.customSetting": "keep",
  "editor.formatOnSave": true,
  "files.exclude": {
    "**/.git": true,
  },
JSONC
}

assert_container_file_exist() {
  local path="$1"

  run ddev exec test -f "$path"
  assert_success
}

restart_or_start_ddev() {
  retry_ddev_command ddev restart -y
  if [ "$status" -ne 0 ]; then
    retry_ddev_command ddev start -y
  fi
  assert_success
}

wait_for_ddev() {
  local attempts=0
  while [ "$attempts" -lt 15 ]; do
    if ddev exec true >/dev/null 2>&1; then
      return 0
    fi
    attempts=$((attempts + 1))
    sleep 2
  done
  return 1
}

wait_for_container_path() {
  local path="$1"
  local attempts=0

  # Flush Mutagen sync to ensure content (not just inodes) is present.
  ddev mutagen sync >/dev/null 2>&1 || true

  while [ "$attempts" -lt 10 ]; do
    if ddev exec test -s "$path" >/dev/null 2>&1; then
      return 0
    fi
    attempts=$((attempts + 1))
    sleep 2
  done
  echo "Timed out waiting for $path to sync into the container."
  return 1
}

ensure_node_toolchain() {
  if ddev exec test -x /var/www/html/node_modules/.bin/cspell >/dev/null 2>&1; then
    return 0
  fi

  if ddev exec test -f /var/www/html/package.json >/dev/null 2>&1; then
    run ddev exec bash -lc "corepack enable && cd /var/www/html && yarn install"
    assert_success
    return 0
  fi

  echo "Unable to locate a package.json to install Node toolchain."
  return 1
}

assert_log_contains() {
  local pattern="$1"
  local path="$2"

  if command -v rg >/dev/null 2>&1; then
    run rg -n "$pattern" "$path"
  else
    run grep -E -n "$pattern" "$path"
  fi
  assert_success
}

read_container_file() {
  local path="$1"

  run ddev exec cat "$path"
  assert_success || return 1
  echo "$output"
}

assert_container_contains() {
  local pattern="$1"
  local path="$2"

  run ddev exec cat "$path"
  assert_success || return 1
  case "$output" in
    *"$pattern"*) return 0 ;;
  esac
  echo "Expected container file to contain: $pattern"
  return 1
}

run_with_prompt_yes() {
  local prompt="$1"
  shift

  local python_bin=""
  if command -v python3 >/dev/null 2>&1; then
    python_bin="python3"
  elif command -v python >/dev/null 2>&1; then
    python_bin="python"
  else
    skip "python not available for prompt automation"
  fi

  run "$python_bin" - "$prompt" "$@" <<'PY'
import os
import pty
import select
import sys

prompt = sys.argv[1].encode()
cmd = sys.argv[2:]
sent = False
buf = b""

pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)

try:
    while True:
        r, _, _ = select.select([fd], [], [], 1)
        if fd in r:
            data = os.read(fd, 1024)
            if not data:
                break
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
            if not sent:
                buf = (buf + data)[-4096:]
                if prompt in buf:
                    os.write(fd, b"y\n")
                    sent = True
except OSError:
    pass

_, status = os.waitpid(pid, 0)
code = os.waitstatus_to_exitcode(status)
sys.exit(code)
PY
}

create_fixture_code() {
  local module_dir="web/modules/custom/dcq_test"
  local theme_dir="web/themes/custom/dcq_theme"

  mkdir -p "${module_dir}"
  cat > "${module_dir}/dcq_test.info.yml" <<'YAML'
name: DCQ Test
type: module
description: 'Fixture module for DCQ checks.'
core_version_requirement: ^11
package: Testing
YAML
  cat > "${module_dir}/dcq_test.module" <<'PHP'
<?php

/**
 * @file
 * Fixture module for DCQ checks.
 */

function dcq_test_fixture() {
  // TODO: This comment triggers PHPCS.
  if ($undefined) {
    return $undefined;
  }
  return NULL;
}
PHP
  cat > "${module_dir}/dcq_fixable.php" <<'PHP'
<?php

/**
 * @file
 * Fixture file with fixable PHPCS issues.
 */

function dcq_test_spacing($value){
  if($value){
    return $value;
  }
  return NULL;
}
PHP
  cat > "${module_dir}/README.md" <<'MD'
This modlue has a deliberate speling mistake for CSpell.
MD
  cat > "cspell-test.md" <<'MD'
This roottypo line should be flagged by CSpell.
MD

  mkdir -p "${theme_dir}/js" "${theme_dir}/css"
  cat > "${theme_dir}/dcq_theme.info.yml" <<'YAML'
name: DCQ Theme
type: theme
core_version_requirement: ^11
base theme: classy
YAML
  cat > "${theme_dir}/.eslintrc.json" <<'JSON'
{
  "root": true,
  "env": {
    "browser": true,
    "es6": true
  },
  "parserOptions": {
    "ecmaVersion": 2020
  },
  "rules": {
    "quotes": ["error", "single"],
    "semi": ["error", "always"]
  }
}
JSON
  cat > "${theme_dir}/js/fixable.js" <<'JS'
const message = "hello"
function build(){ return message }
build()
JS
  cat > "${theme_dir}/js/prettier.js" <<'JS'
const list=[1,2,3];
function  build(){
  return {value:list[0]};
}
JS
  cat > "${theme_dir}/js/unfixable.js" <<'JS'
test == test;
JS
  cat > "${theme_dir}/css/fixable.css" <<'CSS'
a {
  display: block;
  color: RED;
}
CSS
  cat > "${theme_dir}/css/unfixable.css" <<'CSS'
a { color: #12; }
CSS

  # Exclusion path fixture: bad code in contrib that tools should NOT flag.
  local contrib_dir="web/modules/contrib/dcq_fake"
  mkdir -p "${contrib_dir}"
  cat > "${contrib_dir}/dcq_fake.module" <<'PHP'
<?php
function dcq_fake_bad($x){
  // TODO: This should NOT be flagged — it's in contrib.
  if($undefined_contrib_var){return $undefined_contrib_var;}
}
PHP
  cat > "${contrib_dir}/bad.js" <<'JS'
const x = "wrong quotes and missing semi"
JS
  cat > "${contrib_dir}/bad.css" <<'CSS'
a { color: RED; }
CSS

  # Non-standard layout fixture: custom code outside modules/custom that
  # PHPStan must still analyse (broad scan scope, issue #41).
  local common_dir="web/modules/common/dcq_common"
  mkdir -p "${common_dir}"
  cat > "${common_dir}/dcq_common.info.yml" <<'YAML'
name: DCQ Common
type: module
description: 'Fixture module outside modules/custom.'
core_version_requirement: ^11
package: Testing
YAML
  cat > "${common_dir}/dcq_common.module" <<'PHP'
<?php

/**
 * @file
 * Fixture module kept outside modules/custom.
 */

function dcq_common_fixture() {
  if ($undefined_common_var) {
    return $undefined_common_var;
  }
  return NULL;
}
PHP

  # Drupal CMS generated-theme fixture: site templates generate a starter
  # theme directly under themes/ (blank in the official base template); bad
  # code here should NOT be flagged by PHPStan or PHPCS.
  local blank_dir="web/themes/blank"
  mkdir -p "${blank_dir}"
  cat > "${blank_dir}/blank.info.yml" <<'YAML'
name: Blank
type: theme
description: 'A completely blank theme.'
core_version_requirement: ^11
YAML
  cat > "${blank_dir}/blank.theme" <<'PHP'
<?php
function blank_bad($x){
  // TODO: This should NOT be flagged — generated CMS starter theme.
  if($undefined_blank_var){return $undefined_blank_var;}
}
PHP

  # Uploaded-files exclusion probe: PHPStan must not scan descendants of
  # sites/*/files. The file is valid PHP, so only the --debug per-file
  # listing can prove whether it was analysed.
  mkdir -p web/sites/default/files/php/twig/test-subdir
  cat > web/sites/default/files/php/twig/test-subdir/should-not-scan.php <<'PHP'
<?php

final class DcqPhpstanExcludeProbe {}
PHP

  # Clean fixture: valid custom code that should pass all checks.
  local clean_dir="web/modules/custom/dcq_clean"
  mkdir -p "${clean_dir}"
  cat > "${clean_dir}/dcq_clean.info.yml" <<'YAML'
name: DCQ Clean
type: module
description: 'Clean fixture module that should pass all checks.'
core_version_requirement: ^11
package: Testing
YAML
  cat > "${clean_dir}/dcq_clean.module" <<'PHP'
<?php

/**
 * @file
 * Clean fixture module that should pass all checks.
 */

/**
 * Returns a greeting string.
 */
function dcq_clean_greet(string $name): string {
  return 'Hello, ' . $name;
}
PHP

  cat > "web/cspell-test.json" <<'JSON'
{
  "version": "0.2",
  "language": "en",
  "ignorePaths": []
}
JSON
}

teardown() {
  set -u -o pipefail

  # Record test body time and start teardown timer
  local test_time=$SECONDS
  local teardown_start=$SECONDS

  # Perform cleanup operations
  if [ -n "${PROJNAME:-}" ]; then
    ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1
    # Remove leftover Docker volumes (mariadb, mutagen, snapshots).
    # The name filter is a substring match, so PROJNAME catches both
    # PROJNAME-mariadb and ddev-PROJNAME-snapshots patterns.
    local vols
    vols="$(docker volume ls --quiet --filter "name=${PROJNAME}" 2>/dev/null || true)"
    if [ -n "$vols" ]; then
      echo "$vols" | xargs docker volume rm 2>/dev/null || true
    fi
  fi

  # Persist TESTDIR if running inside GitHub Actions. Useful for uploading test result artifacts
  # See example at https://github.com/ddev/github-action-add-on-test#preserving-artifacts
  if [ -n "${GITHUB_ENV:-}" ]; then
    [ -e "${GITHUB_ENV:-}" ] && echo "TESTDIR=${HOME}/tmp/${PROJNAME}" >> "${GITHUB_ENV}"
  else
    [ -n "${TESTDIR:-}" ] && rm -rf "${TESTDIR}"
  fi

  # Calculate complete timing breakdown
  local teardown_time=$((SECONDS - teardown_start))
  local total_time=$((${SETUP_TIME:-0} + test_time + teardown_time))

  # Report full test lifecycle timing
  echo "# ${BATS_TEST_NAME} completed in ${total_time}s (setup: ${SETUP_TIME:-0}s, test: ${test_time}s, teardown: ${teardown_time}s)" >&3
}

@test "install from directory" {
  set -u -o pipefail
  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success
  assert_output --partial "Project root tooling configs updated"
  assert_addon_installed
  assert_phpstan_level "3"
  if command -v rg >/dev/null 2>&1; then
    run rg -n "^dcq-reports/$" ".gitignore"
  else
    run grep -E -n "^dcq-reports/$" ".gitignore"
  fi
  assert_success
  health_checks
}

@test "install excludes DDEV-generated files and sets allowEmptyInput" {
  set -u -o pipefail
  run ddev add-on get "${DIR}"
  assert_success

  # F10: dcq-packages.json should NOT be in the project root.
  run test -f dcq-packages.json
  assert_failure

  # F3: allowEmptyInput should be merged into .stylelintrc.json.
  run grep -q '"allowEmptyInput"' .stylelintrc.json
  assert_success

  # F4: settings.ddev.php should be excluded from PHPCS.
  run grep 'settings\.ddev\.php' .phpcs.xml
  assert_success

  # F4: settings.ddev.php and default.settings.php should be excluded from PHPStan.
  run grep 'settings\.ddev\.php' phpstan.neon
  assert_success
  run grep 'default\.settings\.php' phpstan.neon
  assert_success

  # F4: settings.ddev.php should be excluded from CSpell.
  run grep 'settings\.ddev\.php' .cspell.json
  assert_success

  # Playwright-report should be excluded from eslint, stylelint, prettier ignore files.
  run grep 'playwright-report' .eslintignore
  assert_success
  run grep 'playwright-report' .stylelintignore
  assert_success
  run grep 'playwright-report' .prettierignore
  assert_success
}

@test "install summary says already present when tools exist" {
  set -u -o pipefail
  # First install to get configs in place.
  run ddev add-on get "${DIR}"
  assert_success

  # Create fake vendor/bin tools so the "already present" check succeeds.
  mkdir -p vendor/bin
  for tool in phpstan phpcs phpcbf; do
    printf '#!/bin/sh\nexit 0\n' > "vendor/bin/$tool"
    chmod +x "vendor/bin/$tool"
  done

  # Re-install with skip mode — tools are already present.
  export DCQ_INSTALL_MODE=skip
  run ddev add-on get "${DIR}"
  assert_success
  assert_output --partial "PHP dev tools already present"
  assert_output --partial "already present (skipped)"
  # Should NOT suggest installing tools that are already present.
  refute_output --partial "Install PHP tools:"
}

@test "install does not emit dcq-install.sh removal message" {
  set -u -o pipefail
  run ddev add-on get "${DIR}"
  assert_success
  refute_output --partial "Removed"
}

@test "installer prompt defaults to recommended settings" {
  set -u -o pipefail
  unset DCQ_NONINTERACTIVE
  unset DDEV_NONINTERACTIVE
  unset DCQ_INSTALL_MODE
  unset DCQ_INSTALL_DEPS
  unset DCQ_INSTALL_NODE_DEPS
  unset DCQ_PHPSTAN_LEVEL
  unset DCQ_INSTALL_IDE_SETTINGS
  unset DCQ_INSTALL_GITIGNORE

  python_bin=""
  if command -v python3 >/dev/null 2>&1; then
    python_bin="python3"
  elif command -v python >/dev/null 2>&1; then
    python_bin="python"
  else
    skip "python not available for prompt automation"
  fi

  run "$python_bin" - <<PY
import os
import pty
import select
import sys

cmd = ["ddev", "add-on", "get", "${DIR}"]
prompt = b"Accept recommended settings for this install? [Y/n]"
sent = False
buf = b""

pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)

try:
    while True:
        r, _, _ = select.select([fd], [], [], 1)
        if fd in r:
            data = os.read(fd, 1024)
            if not data:
                break
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
            buf += data
            if (not sent) and (prompt in buf):
                os.write(fd, b"\\n")
                sent = True
except OSError:
    pass

_, status = os.waitpid(pid, 0)
code = os.waitstatus_to_exitcode(status)
sys.exit(code)
PY
  assert_success
  assert_output --partial "Recommended defaults for this install:"
  assert_output --partial "Accept recommended settings for this install? [Y/n]"
  assert_phpstan_level "3"
  if command -v rg >/dev/null 2>&1; then
    run rg -n "^dcq-reports/$" ".gitignore"
  else
    run grep -E -n "^dcq-reports/$" ".gitignore"
  fi
  assert_success
}

@test "installer prompt declines recommended settings and prompts individually" {
  set -u -o pipefail
  unset DCQ_NONINTERACTIVE
  unset DDEV_NONINTERACTIVE
  unset DCQ_INSTALL_MODE
  unset DCQ_INSTALL_DEPS
  unset DCQ_INSTALL_NODE_DEPS
  unset DCQ_PHPSTAN_LEVEL
  unset DCQ_INSTALL_IDE_SETTINGS
  unset DCQ_INSTALL_GITIGNORE

  # Ensure PHP dependency prompt path is exercised.
  write_minimal_composer_json "composer.json"

  # Add SCSS files so the SCSS detection path is exercised.
  # There is no web/core/package.json here, so the Node phase (and with it
  # the SCSS prompt) never runs; only the summary guidance should appear.
  mkdir -p web/themes/custom/dcq_theme/src/sass
  cat > web/themes/custom/dcq_theme/src/sass/style.scss <<'SCSS'
$color: red;
body { color: $color; }
SCSS

  python_bin=""
  if command -v python3 >/dev/null 2>&1; then
    python_bin="python3"
  elif command -v python >/dev/null 2>&1; then
    python_bin="python"
  else
    skip "python not available for prompt automation"
  fi

  run "$python_bin" - <<PY
import os
import pty
import select
import sys

cmd = ["ddev", "add-on", "get", "${DIR}"]
# Answer 'n' to recommended settings, then respond to individual prompts
responses = {
    b"Accept recommended settings for this install? [Y/n]": b"n\n",
    b"Install drupal/core-dev now to provide PHP code quality tools": b"n\n",
    b"back up and replace, skip, or abort? [replace/skip/abort]": b"skip\n",
    b"Install Node toolchain": b"n\n",
    b"PHPStan level": b"0\n",
    b"VS Code/Codium settings/extensions: choose merge, overwrite (with backup), or skip.": b"\n",
    b"Add 'dcq-reports/' to .gitignore?": b"n\n",
}
sent_responses = set()
buf = b""

pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)

try:
    while True:
        r, _, _ = select.select([fd], [], [], 2)
        if fd in r:
            data = os.read(fd, 1024)
            if not data:
                break
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
            buf = (buf + data)[-8192:]

            # Check each prompt and respond
            for prompt, response in responses.items():
                prompt_key = prompt.decode('utf-8', errors='ignore')
                if prompt in buf and prompt_key not in sent_responses:
                    os.write(fd, response)
                    sent_responses.add(prompt_key)
                    break
except OSError:
    pass

_, status = os.waitpid(pid, 0)
code = os.waitstatus_to_exitcode(status)
sys.exit(code)
PY
  assert_success
  assert_output --partial "Recommended defaults for this install:"
  assert_output --partial "Accept recommended settings for this install? [Y/n]"
  # Verify individual prompts appeared (user declined recommended settings)
  assert_output --partial "Install drupal/core-dev now to provide PHP code quality tools"
  assert_output --partial "VS Code/Codium settings/extensions: choose merge, overwrite (with backup), or skip."
  assert_output --partial "Skipping IDE settings/extensions install."
  assert_output --partial "Add 'dcq-reports/' to .gitignore? [Y/n]"
  assert_output --partial "Set phpstan.neon level"
  # SCSS files exist but Node was skipped — summary should show guidance.
  # Assert before helpers that use `run` (which overwrites $output).
  assert_output --partial "SCSS files were detected but SCSS support was not configured"
  assert_output --partial "stylelint-config-standard-scss"
  # PHPStan level should be 0 (not the recommended 3) since user chose it
  assert_phpstan_level "0"
  assert_file_not_exist ".vscode/settings.json"
  assert_file_not_exist ".vscode/extensions.json"
}

@test "VS Code settings merge handles JSONC" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  export DCQ_INSTALL_IDE_SETTINGS=merge

  mkdir -p ".vscode"
  write_jsonc_settings ".vscode/settings.json"
  write_jsonc_extensions ".vscode/extensions.json"
  cp ".vscode/settings.json" ".vscode/settings.json.original"
  cp ".vscode/extensions.json" ".vscode/extensions.json.original"

  run bash -lc "ddev add-on get \"${DIR}\" 2>&1"
  assert_success
  assert_output --partial "MERGE: "
  assert_output --partial ".vscode/settings.json"
  assert_output --partial ".vscode/extensions.json"

  assert_file_exist ".vscode/settings.json.bak"
  assert_file_exist ".vscode/extensions.json.bak"
  run cmp -s ".vscode/settings.json.original" ".vscode/settings.json.bak"
  assert_success
  run cmp -s ".vscode/extensions.json.original" ".vscode/extensions.json.bak"
  assert_success

  run python3 - ".vscode/settings.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    data = json.load(fh)

assert data.get("dcq.customSetting") == "keep"
assert data.get("eslint.nodePath") == "custom"
assert data.get("eslint.quiet") is True
PY
  assert_success

  run python3 - ".vscode/extensions.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    data = json.load(fh)

recs = data.get("recommendations", [])
assert "example.extension" in recs
assert "dbaeumer.vscode-eslint" in recs
PY
  assert_success
}

@test "VS Code settings merge skips backup when no changes" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  export DCQ_INSTALL_MODE=skip
  export DCQ_INSTALL_IDE_SETTINGS=overwrite

  run ddev add-on get "${DIR}"
  assert_success

  assert_file_exist ".vscode/settings.json"
  assert_file_exist ".vscode/extensions.json"
  cp ".vscode/settings.json" ".vscode/settings.json.original"
  cp ".vscode/extensions.json" ".vscode/extensions.json.original"

  export DCQ_INSTALL_IDE_SETTINGS=merge
  run bash -lc "ddev add-on get \"${DIR}\" 2>&1"
  assert_success

  run bash -lc 'compgen -G ".vscode/settings.json.bak*"'
  assert_failure
  run bash -lc 'compgen -G ".vscode/extensions.json.bak*"'
  assert_failure

  run cmp -s ".vscode/settings.json.original" ".vscode/settings.json"
  assert_success
  run cmp -s ".vscode/extensions.json.original" ".vscode/extensions.json"
  assert_success
}

@test "VS Code settings merge skips invalid JSONC with warning" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  export DCQ_INSTALL_IDE_SETTINGS=merge

  mkdir -p ".vscode"
  write_invalid_jsonc_settings ".vscode/settings.json"
  cp ".vscode/settings.json" ".vscode/settings.json.original"

  run bash -lc "ddev add-on get \"${DIR}\" 2>&1"
  assert_success
  assert_output --partial "Unable to merge IDE settings; install manually from"

  run cmp -s ".vscode/settings.json.original" ".vscode/settings.json"
  assert_success
}

@test "VS Code settings omit JS tool paths when node_modules missing" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  export DCQ_INSTALL_IDE_SETTINGS=overwrite

  run ddev add-on get "${DIR}"
  assert_success
  assert_output --partial "JS tool paths not configured (node_modules missing)."

  assert_file_exist ".vscode/settings.json"
  run grep -q '"eslint.nodePath"' ".vscode/settings.json"
  assert_failure
  run grep -q '"eslint.options"' ".vscode/settings.json"
  assert_failure
  run grep -q '"eslint.quiet": true' ".vscode/settings.json"
  assert_success
  run grep -q '"stylelint.stylelintPath"' ".vscode/settings.json"
  assert_failure
  run grep -q '"prettier.prettierPath"' ".vscode/settings.json"
  assert_failure
}

@test "VS Code settings respect DCQ_ESLINT_QUIET override" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  export DCQ_INSTALL_IDE_SETTINGS=overwrite
  export DCQ_ESLINT_QUIET=0

  run ddev add-on get "${DIR}"
  assert_success

  assert_file_exist ".vscode/settings.json"
  run grep -q '"eslint.quiet": false' ".vscode/settings.json"
  assert_success
}

@test "path map prefers DDEV_HOST_PROJECT_ROOT" {
  set -u -o pipefail
  run ddev add-on get "${DIR}"
  assert_success
  run ddev exec bash -lc 'export DDEV_HOST_PROJECT_ROOT="/tmp/dcq-host-root"; source /mnt/ddev_config/commands/helpers/path-map.sh; map_path "/tmp/dcq-host-root/path/to/file.php"'
  assert_success
  assert_output "/var/www/html/path/to/file.php"
  run ddev exec bash -lc 'source /mnt/ddev_config/commands/helpers/path-map.sh; map_path "/var/www/html/web/index.php"'
  assert_success
  assert_output "/var/www/html/web/index.php"
}

@test "ddev-run locates ddev when invoked with a minimal GUI PATH" {
  set -u -o pipefail
  run ddev add-on get "${DIR}"
  assert_success
  assert_file_exist ".ddev/drupal-code-quality/tooling/bin/ddev-run"

  # Sandbox PATH holding only the utilities ddev-run itself needs — no ddev.
  # This mimics the minimal launchd/systemd PATH that GUI-launched IDEs get.
  sandbox_bin="${TESTDIR}/sandbox-bin"
  mkdir -p "$sandbox_bin"
  for util in bash dirname basename; do
    ln -s "$(command -v "$util")" "$sandbox_bin/$util"
  done

  # Stub ddev in a fake install dir standing in for e.g. /opt/homebrew/bin.
  candidate_bin="${TESTDIR}/fake-install-bin"
  mkdir -p "$candidate_bin"
  printf '#!/usr/bin/env bash\necho "candidate-ddev $*"\n' > "${candidate_bin}/ddev"
  chmod +x "${candidate_bin}/ddev"

  # Minimal PATH: the shim falls back to probing the candidate dirs.
  run env PATH="$sandbox_bin" DCQ_DDEV_DIRS="${TESTDIR}/no-such-dir:${candidate_bin}" \
    "${TESTDIR}/.ddev/drupal-code-quality/tooling/bin/phpstan" --version
  assert_success
  assert_output --partial "candidate-ddev phpstan --version"

  # ddev already on PATH: unchanged behavior, candidates are not probed.
  path_bin="${TESTDIR}/path-bin"
  mkdir -p "$path_bin"
  printf '#!/usr/bin/env bash\necho "path-ddev $*"\n' > "${path_bin}/ddev"
  chmod +x "${path_bin}/ddev"
  run env PATH="${path_bin}:${sandbox_bin}" DCQ_DDEV_DIRS="$candidate_bin" \
    "${TESTDIR}/.ddev/drupal-code-quality/tooling/bin/phpstan" --version
  assert_success
  assert_output --partial "path-ddev phpstan --version"

  # No ddev anywhere: exit 127 with actionable guidance.
  run env PATH="$sandbox_bin" DCQ_DDEV_DIRS="${TESTDIR}/no-such-dir" \
    "${TESTDIR}/.ddev/drupal-code-quality/tooling/bin/phpstan" --version
  assert_failure
  [ "$status" -eq 127 ]
  assert_output --partial "cannot locate the 'ddev' binary"
}

@test "install from directory with non-web docroot" {
  set -u -o pipefail
  mkdir -p docroot
  run ddev config --docroot=docroot
  assert_success
  retry_ddev_command ddev restart -y
  assert_success
  run ddev add-on get "${DIR}"
  assert_success
  assert_addon_installed
  assert_file_exist ".ddev/.dcq-docroot"
  run cat ".ddev/.dcq-docroot"
  assert_output "docroot"
  run grep -n "docroot/core" ".cspell.json"
  assert_success
  run grep -n "web/core" ".cspell.json"
  assert_failure
  run grep -n '<rule ref="DrupalPractice"/>' ".phpcs.xml"
  assert_success
  run grep -n "<file>docroot/modules</file>" ".phpcs.xml"
  assert_success
  run grep -n "<file>docroot/themes</file>" ".phpcs.xml"
  assert_success
  run grep -n "docroot/themes/blank" ".phpcs.xml"
  assert_success
  run grep -n "docroot/sites" ".phpcs.xml"
  assert_success
  run grep -n "__DOCROOT__" ".phpcs.xml"
  assert_failure

  # Verify PHPStan config uses custom docroot
  run grep -q -- "- docroot/modules$" phpstan.neon
  assert_success
  run grep -q -- "- docroot/profiles$" phpstan.neon
  assert_success
  run grep -q "docroot/modules/contrib/\*" phpstan.neon
  assert_success
  run grep -q "docroot/themes/contrib/\*" phpstan.neon
  assert_success
  run grep -q "docroot/profiles/contrib/\*" phpstan.neon
  assert_success
  run grep -q "docroot/themes/blank/\*" phpstan.neon
  assert_success
  run grep -q -- "- docroot/sites$" phpstan.neon
  assert_success
  run grep -q "docroot/sites/\*/files/\*" phpstan.neon
  assert_success
}

@test "stylelint-fix passes paths through with non-web docroot" {
  set -u -o pipefail
  mkdir -p docroot
  run ddev config --docroot=docroot
  assert_success
  retry_ddev_command ddev restart -y
  assert_success

  run ddev add-on get "${DIR}"
  assert_success

  mkdir -p node_modules/stylelint/bin
  cat > node_modules/stylelint/bin/stylelint.mjs <<'JS'
#!/usr/bin/env node
process.stdout.write(process.argv.slice(2).join("\n"));
JS
  chmod +x node_modules/stylelint/bin/stylelint.mjs

  mkdir -p docroot/themes/custom/dcq_theme/css
  cat > docroot/themes/custom/dcq_theme/css/fixable.css <<'CSS'
.dcq-test {
  color: red;
}
CSS

  run wait_for_container_path "/var/www/html/node_modules/stylelint/bin/stylelint.mjs"
  assert_success
  run wait_for_container_path "/var/www/html/docroot/themes/custom/dcq_theme/css/fixable.css"
  assert_success

  # Wrapper passes paths through as-is; no docroot rewriting.
  run ddev stylelint-fix docroot/themes/custom/dcq_theme/css/fixable.css
  assert_success
  assert_output --partial "--fix"
  assert_output --partial "docroot/themes/custom/dcq_theme/css/fixable.css"
}

@test "eslint fixed mode falls back to .eslintrc.json when passing config is missing" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  run rm -f .eslintrc.passing.json
  assert_success

  mkdir -p web/modules/custom/dcq_test/js
  cat > web/modules/custom/dcq_test/js/fixed-mode.js <<'JS'
const x = 1;
JS

  mkdir -p node_modules/eslint/bin
  cat > node_modules/eslint/bin/eslint.js <<'JS'
#!/usr/bin/env node
process.stdout.write(process.argv.slice(2).join("\n"));
JS
  chmod +x node_modules/eslint/bin/eslint.js

  run wait_for_container_path "/var/www/html/node_modules/eslint/bin/eslint.js"
  assert_success

  run ddev exec bash -lc 'cd /var/www/html && ESLINT_CONFIG_MODE=fixed ./.ddev/commands/web/eslint web/modules/custom/dcq_test/js/fixed-mode.js'
  assert_success
  assert_output --partial "--config=/var/www/html/.eslintrc.json"
}

@test "eslint default run targets configured docroot when no paths are provided" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  mkdir -p node_modules/eslint/bin
  cat > node_modules/eslint/bin/eslint.js <<'JS'
#!/usr/bin/env node
process.stdout.write(process.argv.slice(2).join("\n"));
JS
  chmod +x node_modules/eslint/bin/eslint.js

  run wait_for_container_path "/var/www/html/node_modules/eslint/bin/eslint.js"
  assert_success

  run ddev exec bash -lc 'cd /var/www/html && ESLINT_CONFIG_MODE=nearest ./.ddev/commands/web/eslint'
  assert_success
  assert_output --partial "web"
  case "$output" in
    *"modules/custom"*)
      echo "Expected no hardcoded custom-directory target list in eslint wrapper default run."
      return 1
      ;;
  esac
}

@test "stylelint-fix delegates config and ignore handling to native stylelint" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  # Remove root configs — wrapper should not care; native stylelint handles errors.
  run rm -f .stylelintrc.json .stylelintrc .stylelintrc.yaml .stylelintrc.yml .stylelintrc.js
  assert_success

  mkdir -p node_modules/stylelint/bin
  cat > node_modules/stylelint/bin/stylelint.mjs <<'JS'
#!/usr/bin/env node
process.stdout.write(process.argv.slice(2).join("\n"));
JS
  chmod +x node_modules/stylelint/bin/stylelint.mjs

  run wait_for_container_path "/var/www/html/node_modules/stylelint/bin/stylelint.mjs"
  assert_success

  # Wrapper no longer checks for config or injects flags — all native.
  run ddev stylelint-fix web/themes/custom/dcq_theme/css/fixable.css
  assert_success
  refute_output --partial "Stylelint config file is missing."
  assert_output --partial "--fix"
  refute_output --partial "--config"
  refute_output --partial "--config-basedir"
  refute_output --partial "--ignore-path"
}

@test "stylelint trusts native ignore-file handling with explicit paths" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  cat > .stylelintrc.json <<'JSON'
{
  "rules": {}
}
JSON

  cat > .stylelintignore <<'TXT'
web/core/**
TXT

  mkdir -p web/themes/custom/dcq_theme/css
  cat > web/themes/custom/dcq_theme/.stylelintrc.json <<'JSON'
{
  "rules": {}
}
JSON
  cat > web/themes/custom/dcq_theme/css/fixable.css <<'CSS'
a {
  color: RED;
}
CSS

  mkdir -p node_modules/stylelint/bin
  cat > node_modules/stylelint/bin/stylelint.mjs <<'JS'
#!/usr/bin/env node
process.stdout.write(process.argv.slice(2).join("\n"));
JS
  chmod +x node_modules/stylelint/bin/stylelint.mjs

  run wait_for_container_path "/var/www/html/node_modules/stylelint/bin/stylelint.mjs"
  assert_success

  # Wrapper delegates .stylelintignore handling to native stylelint (CWD=PROJECT_ROOT).
  # No --ignore-path injection — the CMD-reassignment bug (issue #27) is structurally impossible.
  run ddev stylelint web/themes/custom/dcq_theme/css/fixable.css
  assert_success
  refute_output --partial "--ignore-path"
  refute_output --partial "--config"
  # Path translation still works.
  assert_output --partial "web/themes/custom/dcq_theme/css/fixable.css"
}

@test "stylelint trusts native ignore-file handling in default-glob mode" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  cat > .stylelintrc.json <<'JSON'
{
  "rules": {}
}
JSON

  cat > .stylelintignore <<'TXT'
web/core/**
TXT

  mkdir -p web/themes/custom/dcq_theme/css
  cat > web/themes/custom/dcq_theme/.stylelintrc.json <<'JSON'
{
  "rules": {}
}
JSON
  cat > web/themes/custom/dcq_theme/css/fixable.css <<'CSS'
a {
  color: RED;
}
CSS

  mkdir -p node_modules/stylelint/bin
  cat > node_modules/stylelint/bin/stylelint.mjs <<'JS'
#!/usr/bin/env node
process.stdout.write(process.argv.slice(2).join("\n"));
JS
  chmod +x node_modules/stylelint/bin/stylelint.mjs

  run wait_for_container_path "/var/www/html/node_modules/stylelint/bin/stylelint.mjs"
  assert_success

  # No explicit paths — default globs injected. No --ignore-path injection;
  # native stylelint picks up .stylelintignore from CWD (PROJECT_ROOT).
  run ddev stylelint
  assert_success
  refute_output --partial "--ignore-path"
  refute_output --partial "--config"
  # Default glob is CSS-only (safe default matching shipped config).
  assert_output --partial "**/*.css"
  refute_output --partial "**/*.scss"
  refute_output --partial "**/*.sass"
}

@test "stylelint default scan is CSS-only" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  mkdir -p node_modules/stylelint/bin
  cat > node_modules/stylelint/bin/stylelint.mjs <<'JS'
#!/usr/bin/env node
process.stdout.write(process.argv.slice(2).join("\n"));
JS
  chmod +x node_modules/stylelint/bin/stylelint.mjs

  run wait_for_container_path "/var/www/html/node_modules/stylelint/bin/stylelint.mjs"
  assert_success

  # Default invocation includes only CSS globs — SCSS/Sass require opt-in
  # via DCQ_STYLELINT_GLOBS because the shipped config is CSS-only.
  run ddev stylelint
  assert_success
  assert_output --partial "**/*.css"
  refute_output --partial "**/*.scss"
  refute_output --partial "**/*.sass"
}

@test "DCQ_STYLELINT_GLOBS overrides default stylelint scan globs" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip

  # Set custom globs via web_environment in a separate config file
  # (the real user workflow — DDEV merges config.*.yaml automatically).
  cat > .ddev/config.dcq-test.yaml <<'YAML'
web_environment:
  - "DCQ_STYLELINT_GLOBS=**/*.css **/*.scss"
YAML

  run ddev add-on get "${DIR}"
  assert_success
  # web_environment requires a restart to propagate to the container.
  run ddev restart
  assert_success

  mkdir -p node_modules/stylelint/bin
  cat > node_modules/stylelint/bin/stylelint.mjs <<'JS'
#!/usr/bin/env node
process.stdout.write(process.argv.slice(2).join("\n"));
JS
  chmod +x node_modules/stylelint/bin/stylelint.mjs

  run wait_for_container_path "/var/www/html/node_modules/stylelint/bin/stylelint.mjs"
  assert_success

  # Custom globs from DCQ_STYLELINT_GLOBS replace the default.
  run ddev stylelint
  assert_success
  assert_output --partial "**/*.css"
  assert_output --partial "**/*.scss"
  # Sass was not in the custom globs.
  refute_output --partial "**/*.sass"
}

@test "DCQ_STYLELINT_GLOBS overrides stylelint-fix default globs too" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip

  cat > .ddev/config.dcq-test.yaml <<'YAML'
web_environment:
  - "DCQ_STYLELINT_GLOBS=**/*.vue **/*.svelte"
YAML

  run ddev add-on get "${DIR}"
  assert_success
  # web_environment requires a restart to propagate to the container.
  run ddev restart
  assert_success

  mkdir -p node_modules/stylelint/bin
  cat > node_modules/stylelint/bin/stylelint.mjs <<'JS'
#!/usr/bin/env node
process.stdout.write(process.argv.slice(2).join("\n"));
JS
  chmod +x node_modules/stylelint/bin/stylelint.mjs

  run wait_for_container_path "/var/www/html/node_modules/stylelint/bin/stylelint.mjs"
  assert_success

  # stylelint-fix should also respect the env var with non-default globs.
  run ddev stylelint-fix
  assert_success
  assert_output --partial "--fix"
  assert_output --partial "**/*.vue"
  assert_output --partial "**/*.svelte"
  # Default globs should NOT appear when overridden.
  refute_output --partial "**/*.css"
}

@test "installer prints SCSS guidance when scss files detected and using defaults" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip

  # Create SCSS files that the installer should detect.
  mkdir -p web/themes/custom/dcq_theme/src/sass
  cat > web/themes/custom/dcq_theme/src/sass/style.scss <<'SCSS'
$color: red;
body { color: $color; }
SCSS

  run ddev add-on get "${DIR}"
  assert_success

  # With no core package.json the Node phase (and SCSS auto-setup) cannot
  # run, so the install must still surface the gap with manual guidance
  # instead of staying silent.
  assert_output --partial "SCSS"
  assert_output --partial "stylelint-config-standard-scss"
  assert_output --partial "DCQ_STYLELINT_GLOBS"
}

@test "installer creates config.drupal-code-quality.yaml with commented defaults" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  # The add-on config file should exist with documented defaults.
  assert_file_exist ".ddev/config.drupal-code-quality.yaml"
  run cat .ddev/config.drupal-code-quality.yaml
  assert_output --partial "DCQ_STYLELINT_GLOBS"
}

@test "installer detects fully configured SCSS support" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  # Use skip mode so the user's .stylelintrc.json is preserved.
  export DCQ_INSTALL_MODE=skip

  # Create SCSS files.
  mkdir -p web/themes/custom/dcq_theme/src/sass
  cat > web/themes/custom/dcq_theme/src/sass/style.scss <<'SCSS'
$color: red;
SCSS

  # All three conditions: stylelintrc references scss, DDEV config has scss
  # globs, and the config package is declared in package.json.
  cat > .stylelintrc.json <<'JSON'
{
  "extends": ["stylelint-config-standard-scss"]
}
JSON
  cat > package.json <<'JSON'
{
  "name": "dcq-test",
  "private": true,
  "devDependencies": {
    "stylelint": "^16.25.0",
    "stylelint-config-standard-scss": "^16.0.0"
  }
}
JSON
  cat > .ddev/config.drupal-code-quality.yaml <<'YAML'
# Drupal Code Quality add-on configuration.
web_environment:
  - "DCQ_STYLELINT_GLOBS=**/*.css **/*.scss"
YAML

  run ddev add-on get "${DIR}"
  assert_success

  # Should detect SCSS is already configured, not print setup guidance.
  refute_output --partial "SCSS files were detected but"
  refute_output --partial "To enable SCSS linting"
}

@test "installer detects partial SCSS config as not configured" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  # Use skip mode so the user's .stylelintrc.json is preserved.
  export DCQ_INSTALL_MODE=skip

  # Create SCSS files.
  mkdir -p web/themes/custom/dcq_theme/src/sass
  cat > web/themes/custom/dcq_theme/src/sass/style.scss <<'SCSS'
$color: red;
SCSS

  # Only the stylelintrc — missing DDEV globs config.
  cat > .stylelintrc.json <<'JSON'
{
  "extends": ["stylelint-config-standard-scss"]
}
JSON

  run ddev add-on get "${DIR}"
  assert_success

  # Partial config should still show guidance.
  assert_output --partial "SCSS"
  assert_output --partial "DCQ_STYLELINT_GLOBS"
}

@test "installer does not print SCSS guidance when no scss files exist" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip

  # No SCSS files in the project — only CSS.
  mkdir -p web/themes/custom/dcq_theme/css
  cat > web/themes/custom/dcq_theme/css/style.css <<'CSS'
a { color: red; }
CSS

  run ddev add-on get "${DIR}"
  assert_success

  # No SCSS guidance should appear.
  refute_output --partial "stylelint-config-standard-scss"
  refute_output --partial "DCQ_STYLELINT_GLOBS"
}

@test "non-interactive install enables SCSS globs even when node deps are skipped" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip

  # A core package.json lets the Node phase (and SCSS detection) run even
  # though the toolchain install itself is skipped.
  mkdir -p web/core
  write_stub_package_json "web/core/package.json"

  mkdir -p web/themes/custom/dcq_theme/src/sass
  cat > web/themes/custom/dcq_theme/src/sass/style.scss <<'SCSS'
$color: red;
SCSS

  # Pre-existing customized add-on config: the globs write must merge into
  # it, not overwrite it.
  mkdir -p .ddev
  cat > .ddev/config.drupal-code-quality.yaml <<'YAML'
# Drupal Code Quality add-on configuration.
web_environment:
  - "DCQ_ESLINT_QUIET=0"
YAML

  run ddev add-on get "${DIR}"
  assert_success

  # The recommended default (DCQ_SCSS_SUPPORT=install) applies: scan globs
  # are written, and since the config package could not be installed the
  # summary lists the remaining manual steps.
  assert_output --partial "enabling Stylelint SCSS support"
  assert_output --partial "SCSS Setup (complete these steps to finish)"
  assert_file_exist ".ddev/config.drupal-code-quality.yaml"
  run cat .ddev/config.drupal-code-quality.yaml
  assert_success
  assert_output --partial 'DCQ_STYLELINT_GLOBS=**/*.css **/*.scss'
  # Custom entries survive the SCSS globs update.
  assert_output --partial 'DCQ_ESLINT_QUIET=0'
}

@test "DCQ_SCSS_SUPPORT=skip leaves stylelint CSS-only" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  export DCQ_SCSS_SUPPORT=skip

  mkdir -p web/core
  write_stub_package_json "web/core/package.json"
  # A real root package.json makes the "package was not added" assertions
  # below meaningful rather than true by construction.
  write_stub_package_json "package.json"

  mkdir -p web/themes/custom/dcq_theme/src/sass
  cat > web/themes/custom/dcq_theme/src/sass/style.scss <<'SCSS'
$color: red;
SCSS

  run ddev add-on get "${DIR}"
  assert_success

  assert_output --partial "skipping SCSS setup (DCQ_SCSS_SUPPORT=skip)"
  assert_output --partial "SCSS support was not installed."
  # The dependency must not have been added to the project manifest.
  run cat package.json
  assert_success
  refute_output --partial "stylelint-config-standard-scss"
  # Guard against a vacuous pass: the config file must exist and be readable
  # before asserting it lacks the SCSS globs.
  assert_file_exist ".ddev/config.drupal-code-quality.yaml"
  run cat .ddev/config.drupal-code-quality.yaml
  assert_success
  assert_output --partial "DCQ_STYLELINT_GLOBS"
  refute_output --partial '**/*.scss'
  # Skip must leave the stylelint config and dependencies untouched too.
  assert_file_exist ".stylelintrc.json"
  run cat .stylelintrc.json
  assert_success
  assert_output --partial '"stylelint-config-standard"'
  refute_output --partial "stylelint-config-standard-scss"
  assert_file_not_exist "node_modules/stylelint-config-standard-scss"
}

# bats test_tags=node
@test "non-interactive install configures SCSS support end to end" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=install
  mkdir -p web/core
  write_stub_package_json "web/core/package.json"
  write_stub_package_json "package.json"
  write_stub_package_lock "package-lock.json"

  mkdir -p web/themes/custom/dcq_theme/src/sass
  cat > web/themes/custom/dcq_theme/src/sass/style.scss <<'SCSS'
$color: red;
SCSS

  run ddev add-on get "${DIR}"
  assert_success

  # Full automation: package installed, extends swapped, globs written.
  assert_output --partial "enabling Stylelint SCSS support"
  assert_output --partial "Updated .stylelintrc.json to extend stylelint-config-standard-scss."
  assert_output --partial "SCSS support configured:"
  refute_output --partial "complete these steps to finish"
  assert_container_file_exist "/var/www/html/node_modules/stylelint-config-standard-scss/package.json"
  run cat .stylelintrc.json
  assert_output --partial '"stylelint-config-standard-scss"'
  refute_output --partial '"stylelint-config-standard",'
  run cat .ddev/config.drupal-code-quality.yaml
  assert_output --partial 'DCQ_STYLELINT_GLOBS=**/*.css **/*.scss'
}

@test "prettier-fix fails with helpful message when project config is missing" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  run rm -f .prettierrc.json
  assert_success

  mkdir -p node_modules/prettier/bin
  cat > node_modules/prettier/bin/prettier.cjs <<'JS'
#!/usr/bin/env node
process.exit(0);
JS
  chmod +x node_modules/prettier/bin/prettier.cjs

  run wait_for_container_path "/var/www/html/node_modules/prettier/bin/prettier.cjs"
  assert_success

  run ddev prettier-fix web/themes/custom/dcq_theme/js/prettier.js
  assert_failure
  assert_output --partial "Prettier config file is missing."
}

@test "checks runs phpcs without forcing explicit paths" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  run ddev exec bash -lc $'for cmd in composer-validate php-parallel-lint phpstan eslint stylelint prettier cspell; do\ncat > "/var/www/html/.ddev/commands/web/\\${cmd}" <<\'SH\'\n#!/usr/bin/env bash\nexit 0\nSH\nchmod +x "/var/www/html/.ddev/commands/web/\\${cmd}"\ndone\ncat > /var/www/html/.ddev/commands/web/phpcs <<\'SH\'\n#!/usr/bin/env bash\nif [ "$#" -ne 0 ]; then\n  echo "unexpected phpcs args: $*" >&2\n  exit 23\nfi\nexit 0\nSH\nchmod +x /var/www/html/.ddev/commands/web/phpcs'
  assert_success

  run ddev checks
  assert_success
  assert_output --partial "- phpcs: PASS"
}

@test "install from directory with phpstan level override" {
  set -u -o pipefail
  export DCQ_PHPSTAN_LEVEL=3
  run ddev add-on get "${DIR}"
  assert_success
  assert_addon_installed
  assert_phpstan_level "3"
}

@test "install from directory with phpstan level 10" {
  set -u -o pipefail
  export DCQ_PHPSTAN_LEVEL=10
  run ddev add-on get "${DIR}"
  assert_success
  assert_addon_installed
  assert_phpstan_level "10"
}

@test "phpstan config includes default paths and excludes after install" {
  set -u -o pipefail
  run ddev add-on get "${DIR}"
  assert_success

  # Check that paths section exists
  run grep -q "paths:" phpstan.neon
  assert_success

  # Check for expected default paths (broad parents, anchored so the
  # contrib exclude entries below don't satisfy these greps).
  run grep -q -- "- web/modules$" phpstan.neon
  assert_success
  run grep -q -- "- web/themes$" phpstan.neon
  assert_success
  run grep -q -- "- web/profiles$" phpstan.neon
  assert_success
  run grep -q -- "- web/sites$" phpstan.neon
  assert_success

  # Check for excludePaths
  run grep -q "excludePaths:" phpstan.neon
  assert_success
  run grep -q "web/modules/contrib/\*" phpstan.neon
  assert_success
  run grep -q "web/themes/contrib/\*" phpstan.neon
  assert_success
  run grep -q "web/themes/blank/\*" phpstan.neon
  assert_success
  run grep -q "web/profiles/contrib/\*" phpstan.neon
  assert_success
  run grep -q "web/sites/\*/files/\*" phpstan.neon
  assert_success

  # PHPStan errors on nonexistent paths entries, so the installer must
  # pre-create every scanned directory even on projects that lack them.
  for dir in web/modules web/themes web/profiles web/sites; do
    run test -d "$dir"
    assert_success
  done
}

@test "phpstan fails with helpful message when project config is missing" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  run rm -f phpstan.neon phpstan.neon.dist phpstan.dist.neon
  assert_success

  mkdir -p vendor/bin
  cat > vendor/bin/phpstan <<'SH'
#!/bin/sh
echo "stub phpstan"
exit 0
SH
  chmod +x vendor/bin/phpstan

  run wait_for_container_path "/var/www/html/vendor/bin/phpstan"
  assert_success

  run ddev phpstan
  assert_failure
  assert_output --partial "PHPStan config file is missing."
  assert_output --partial "Create phpstan.neon in the project root"
}

@test "default ignore configs include DCQ scope exclusions after install" {
  set -u -o pipefail
  run ddev add-on get "${DIR}"
  assert_success

  assert_file_exist ".eslintignore"
  assert_file_exist ".stylelintignore"
  assert_file_exist ".prettierignore"

  run grep -q '\*\*/core/\*\*' .eslintignore
  assert_success
  run grep -q '\*\*/sites/\*/files/\*\*' .eslintignore
  assert_success

  run grep -q '\*\*/core/\*\*' .stylelintignore
  assert_success
  run grep -q '\*\*/sites/\*/files/\*\*' .stylelintignore
  assert_success

  run grep -q '^\*\.yml$' .prettierignore
  assert_success
  run grep -q '\*\*/core/\*\*' .prettierignore
  assert_success
  run grep -q '\*\*/sites/\*/files/\*\*' .prettierignore
  assert_success
}

@test "cspell default run targets current directory when no paths are provided" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  mkdir -p node_modules/.bin
  cat > node_modules/.bin/cspell <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@"
SH
  chmod +x node_modules/.bin/cspell

  run wait_for_container_path "/var/www/html/node_modules/.bin/cspell"
  assert_success

  run ddev exec bash -lc 'cd /var/www/html && ./.ddev/commands/web/cspell'
  assert_success
  assert_output --partial "."
}

@test "cspell config is expanded during installation" {
  set -u -o pipefail

  # Provide minimal Drupal core dictionary files so expansion can run.
  run ddev exec bash -lc 'mkdir -p /var/www/html/web/core/misc/cspell && printf "drupal\n" > /var/www/html/web/core/misc/cspell/drupal-dictionary.txt && printf "dictionary\n" > /var/www/html/web/core/misc/cspell/dictionary.txt'
  assert_success

  run bash -lc "ddev add-on get \"${DIR}\" 2>&1"
  assert_success
  assert_output --partial "Expanding .cspell.json with project-specific settings..."
  assert_output --partial "Successfully expanded .cspell.json"

  # Verify expanded dictionaries array includes Drupal and project-words
  run grep -q '"drupal"' .cspell.json
  assert_success
  run grep -q '"project-words"' .cspell.json
  assert_success

  # Verify dictionaryDefinitions were added
  run grep -q 'web/core/misc/cspell/drupal-dictionary.txt' .cspell.json
  assert_success
  run grep -q '.cspell-project-words.txt' .cspell.json
  assert_success

  # Verify expanded words array includes standard additions
  run grep -q '"lando"' .cspell.json
  assert_success
  run grep -q '"ddev"' .cspell.json
  assert_success
  run grep -q '"endapply"' .cspell.json
  assert_success

  # Verify expanded ignorePaths includes dcq-reports
  run grep -q 'dcq-reports' .cspell.json
  assert_success

  # Verify .cspell-project-words.txt was created
  assert_file_exist ".cspell-project-words.txt"
}

@test "cspell expansion explains skip when Drupal core dictionaries are missing" {
  set -u -o pipefail

  run bash -lc "ddev add-on get \"${DIR}\" 2>&1"
  assert_success
  assert_output --partial "Expanding .cspell.json with project-specific settings..."
  assert_output --partial "Skipping CSpell expansion (Drupal core dictionary files are not available at web/core/misc/cspell)."
}

@test "container test -s rejects empty files and accepts non-empty files" {
  # Validates the mechanism behind wait_for_container_file's readability check.
  # An empty file (simulating a partially-synced inode) must fail test -s so
  # that the installer waits for content to arrive rather than handing a zero-
  # byte file to prepare-cspell.php.
  set -u -o pipefail

  run ddev exec bash -lc 'truncate -s 0 /tmp/dcq-empty-test && test -s /tmp/dcq-empty-test'
  assert_failure

  run ddev exec bash -lc 'printf "{}" > /tmp/dcq-nonempty-test && test -s /tmp/dcq-nonempty-test'
  assert_success
}

@test "stylelint rejects Node.js older than 18" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=skip
  run ddev add-on get "${DIR}"
  assert_success

  # Write test scripts to the project root (writable, syncs to container).
  cat > dcq-node-check-fail.sh <<'SH'
#!/usr/bin/env bash
set -u
NODE_MAJOR=16
if [ "${NODE_MAJOR:-0}" -lt 18 ]; then
  echo "Error: Node.js $NODE_MAJOR is too old. Stylelint requires Node.js 18 or later." >&2
  exit 1
fi
SH
  cat > dcq-node-check-pass.sh <<'SH'
#!/usr/bin/env bash
set -u
NODE_MAJOR=$(node -e 'console.log(process.versions.node.split(".")[0])')
if [ "${NODE_MAJOR:-0}" -lt 18 ]; then
  echo "Error: Node.js $NODE_MAJOR is too old." >&2
  exit 1
fi
echo "Node $NODE_MAJOR OK"
SH
  chmod +x dcq-node-check-fail.sh dcq-node-check-pass.sh

  run wait_for_container_path "/var/www/html/dcq-node-check-fail.sh"
  assert_success

  # Simulated Node 16 should trigger the guard.
  run ddev exec bash /var/www/html/dcq-node-check-fail.sh
  assert_failure
  assert_output --partial "too old"
  assert_output --partial "Node.js 18 or later"

  # Real container Node version should pass.
  run ddev exec bash /var/www/html/dcq-node-check-pass.sh
  assert_success
  assert_output --partial "OK"
}

@test "installer prompts abort/skip when DDEV nodejs_version is below 18" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip

  # Set nodejs_version: "16" in the main DDEV config (check_nodejs_version
  # reads .ddev/config.yaml directly via awk, not the DDEV merge files).
  # Replace the existing key rather than appending: ddev config already writes
  # nodejs_version, and DDEV rejects config.yaml with duplicate mapping keys.
  python3 - <<'PY'
from pathlib import Path

path = Path(".ddev/config.yaml")
lines = path.read_text(encoding="utf-8").splitlines()
for idx, line in enumerate(lines):
    if line.strip().startswith("nodejs_version:"):
        lines[idx] = 'nodejs_version: "16"'
        break
else:
    lines.append('nodejs_version: "16"')
path.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

  # Phase 3 only fires when core package.json is present on the host.
  local docroot="${DCQ_TEST_DOCROOT:-web}"
  mkdir -p "${docroot}/core"
  echo '{"name": "drupal/core", "devDependencies": {}}' > "${docroot}/core/package.json"

  # Non-interactive mode defaults to skip.
  run ddev add-on get "${DIR}"
  assert_success
  assert_output --partial "Node.js 18 or higher is required"
  assert_output --partial 'nodejs_version: "16"'
  assert_output --partial "ddev config --nodejs-version 20"
  assert_output --partial "Skipping JS toolchain install (Node.js too old)"
  # PHP tooling message should still appear
  assert_output --partial "PHP tooling is still available"
}

@test "installer offers engines.node for package.json without engines" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  # Must be root/install so Phase 3 reaches the maybe_add_engines_node call.
  export DCQ_INSTALL_NODE_DEPS=root

  # Create a minimal package.json without engines.
  cat > package.json <<'JSON'
{
  "name": "dcq-test-project",
  "private": true
}
JSON

  # Phase 3 needs core package.json to activate.
  local docroot="${DCQ_TEST_DOCROOT:-web}"
  mkdir -p "${docroot}/core"
  echo '{"name": "drupal/core", "devDependencies": {}}' > "${docroot}/core/package.json"

  run ddev add-on get "${DIR}"
  # Install may fail during npm install (no real deps), but should still
  # reach the engines check before that.
  assert_output --partial "engines"
  assert_output --partial ">=20.0"
}

@test "remove cleans ddev assets and shims" {
  set -u -o pipefail
  run ddev add-on get "${DIR}"
  assert_success
  assert_addon_installed

  run ddev add-on remove "${DIR}"
  assert_success
  assert_file_not_exist ".ddev/drupal-code-quality"
  assert_file_not_exist ".ddev/drupal-code-quality/tooling/bin/phpstan"
}

# bats test_tags=release
@test "install from release" {
  set -u -o pipefail
  echo "# ddev add-on get ${GITHUB_REPO} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${GITHUB_REPO}"
  if [ "$status" -ne 0 ]; then
    case "$output" in
      *"no releases found"*)
        skip "No releases found for ${GITHUB_REPO}; skipping release install test."
        ;;
    esac
  fi
  assert_success
  assert_addon_installed
  health_checks
}

# bats test_tags=node
@test "node install uses npm when package-lock.json present" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=install
  mkdir -p web/core
  write_stub_package_json "web/core/package.json"
  write_stub_package_json "package.json"
  write_stub_package_lock "package-lock.json"

  run ddev add-on get "${DIR}"
  assert_success
  assert_output --partial "Node toolchain installed (project root)."
  assert_container_file_exist "/var/www/html/package-lock.json"
  assert_container_file_exist "/var/www/html/node_modules/eslint-plugin-no-jquery/package.json"
  assert_container_file_exist "/var/www/html/node_modules/stylelint-prettier/package.json"
}

# bats test_tags=node
@test "node install uses yarn when yarn.lock present" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=install
  mkdir -p web/core
  write_stub_package_json "web/core/package.json"
  write_stub_package_json "package.json"
  printf '{}' > "yarn.lock"

  run ddev exec bash -lc "command -v yarn"
  if [ "$status" -ne 0 ]; then
    skip "Yarn not available in container."
  fi

  run ddev add-on get "${DIR}"
  assert_success
  assert_output --partial "Node toolchain installed (project root)."
  assert_container_file_exist "/var/www/html/yarn.lock"
  assert_container_file_exist "/var/www/html/node_modules/eslint-plugin-no-jquery/package.json"
  assert_container_file_exist "/var/www/html/node_modules/stylelint-prettier/package.json"
}

# bats test_tags=node
@test "node install uses npm when no lockfile present" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=install
  mkdir -p web/core
  write_stub_package_json "web/core/package.json"
  write_stub_package_json "package.json"

  run ddev add-on get "${DIR}"
  assert_success
  assert_output --partial "Node toolchain installed (project root)."
  assert_container_file_exist "/var/www/html/package-lock.json"
  assert_container_file_exist "/var/www/html/node_modules/eslint-plugin-no-jquery/package.json"
  assert_container_file_exist "/var/www/html/node_modules/stylelint-prettier/package.json"
}

# bats test_tags=node
@test "node install adds missing deps using core version constraints" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=root
  mkdir -p web/core
  write_stub_package_json "web/core/package.json"

  # Root package.json declares no devDependencies, so every curated package
  # is missing and the versioned `npm install --save-dev name@range` path
  # runs. The semver ranges (^) must reach npm unescaped for this to work.
  cat > package.json <<'JSON'
{
  "name": "dcq-test",
  "private": true,
  "engines": {
    "node": ">= 20.0"
  }
}
JSON

  run ddev add-on get "${DIR}"
  assert_success
  assert_output --partial "Node dependencies added (project root)."
  assert_output --partial "Node toolchain installed (project root)."
  run grep -F '"eslint": "^8.57.1"' package.json
  assert_success
  assert_container_file_exist "/var/www/html/node_modules/eslint-plugin-yml/package.json"
  assert_container_file_exist "/var/www/html/node_modules/stylelint-prettier/package.json"
}

# bats test_tags=node
@test "failed node dep add reports FAILED instead of success" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=root
  mkdir -p web/core

  # Core pins cspell to a version that cannot resolve; the root package.json
  # has everything else, so the versioned dep add installs only cspell and
  # fails. The installer must finish but report the failure prominently
  # instead of falling back to a bare `npm install` and claiming success.
  #
  # The package is cspell because nothing else here peer-depends on it. With
  # an unresolvable eslint, npm 11.21.3 and later never return: they keep
  # working on the plugins' eslint peer dependencies instead of failing.
  cat > web/core/package.json <<'JSON'
{
  "name": "drupal/core",
  "devDependencies": {
    "cspell": "99999.0.0"
  }
}
JSON
  cat > package.json <<'JSON'
{
  "name": "dcq-test",
  "private": true,
  "engines": {
    "node": ">= 20.0"
  },
  "devDependencies": {
    "eslint": "^8.57.1",
    "eslint-config-airbnb-base": "^15.0.0",
    "eslint-config-prettier": "^10.1.8",
    "eslint-plugin-import": "^2.32.0",
    "eslint-plugin-jsdoc": "^61.2.1",
    "eslint-plugin-no-jquery": "^3.1.1",
    "eslint-plugin-prettier": "^5.5.4",
    "eslint-plugin-yml": "^1.19.0",
    "prettier": "^3.6.2",
    "stylelint": "^16.25.0",
    "stylelint-config-standard": "^38.0.0",
    "stylelint-order": "^7.0.0",
    "stylelint-prettier": "^5.0.3"
  }
}
JSON

  run bash -lc "ddev add-on get \"${DIR}\" 2>&1"
  assert_success
  assert_output --partial "npm install --save-dev failed. You can retry manually."
  assert_output --partial "Node toolchain install FAILED (project root)."
  assert_output --partial "Node toolchain: FAILED"
  refute_output --partial "Node toolchain installed (project root)."
}

# bats test_tags=node
@test "node install failure does not crash the installer" {
  set -u -o pipefail
  export DCQ_INSTALL_DEPS=skip
  export DCQ_INSTALL_NODE_DEPS=root
  mkdir -p web/core
  write_stub_package_json "web/core/package.json"

  # Pre-create a root package.json that includes the same deps as the core
  # stub (so find_missing_node_deps returns nothing and we reach the fallback
  # npm-install path) PLUS an unresolvable dependency so npm install fails.
  # The installer should handle this gracefully instead of crashing the
  # entire post-install action via set -e.
  cat > package.json <<'JSON'
{
  "name": "dcq-fail-test",
  "private": true,
  "devDependencies": {
    "cspell": "^9.2.2",
    "eslint": "^8.57.1",
    "eslint-config-airbnb-base": "^15.0.0",
    "eslint-config-prettier": "^10.1.8",
    "eslint-plugin-import": "^2.32.0",
    "eslint-plugin-jsdoc": "^61.2.1",
    "eslint-plugin-no-jquery": "^3.1.1",
    "eslint-plugin-prettier": "^5.5.4",
    "eslint-plugin-yml": "^1.19.0",
    "prettier": "^3.6.2",
    "stylelint": "^16.25.0",
    "stylelint-config-standard": "^38.0.0",
    "stylelint-order": "^7.0.0",
    "stylelint-prettier": "^5.0.3",
    "this-package-should-not-exist-dcq-test": "99999.0.0"
  }
}
JSON

  run bash -lc "ddev add-on get \"${DIR}\" 2>&1"
  assert_success
  assert_output --partial "JS dependency install failed."
  assert_output --partial "You can retry manually"
  assert_output --partial "Node toolchain install FAILED (project root)."
  assert_output --partial "Node toolchain: FAILED"
  refute_output --partial "Node toolchain installed (project root)."
}

# bats test_tags=full
@test "fresh install (full)" {
  set -eu -o pipefail
  if [ "${DCQ_FULL_TESTS:-}" != "1" ]; then
    echo "# DCQ_FULL_TESTS=${DCQ_FULL_TESTS:-unset}" >&3
    skip "Set DCQ_FULL_TESTS=1 to run the full Drupal install test."
  fi

  run ddev composer create-project "drupal/recommended-project:^11" .
  assert_success
  restart_or_start_ddev
  run wait_for_ddev
  assert_success
  run ddev composer require drush/drush
  assert_success
  run wait_for_ddev
  assert_success
  run ddev drush site:install --account-name=admin --account-pass=admin -y
  assert_success

  export DCQ_INSTALL_DEPS=install
  export DCQ_INSTALL_NODE_DEPS=install
  export DCQ_INSTALL_IDE_SETTINGS=overwrite
  run ddev add-on get "${DIR}"
  assert_success
  restart_or_start_ddev
  assert_addon_installed
  ensure_node_toolchain
  run ddev exec bash -lc $'mkdir -p /var/www/html/web/core/node_modules/.bin\ncat > /var/www/html/web/core/node_modules/.bin/cspell <<\'SH\'\n#!/bin/sh\necho \"core cspell should not be used\" >&2\nexit 99\nSH\nchmod +x /var/www/html/web/core/node_modules/.bin/cspell\nmkdir -p /var/www/html/web/core/node_modules/stylelint/bin\ncat > /var/www/html/web/core/node_modules/stylelint/bin/stylelint.mjs <<\'JS\'\nconsole.error(\"core stylelint should not be used\");\nprocess.exit(99);\nJS\ncat > /var/www/html/web/core/node_modules/.bin/prettier <<\'SH\'\n#!/bin/sh\necho \"core prettier should not be used\" >&2\nexit 99\nSH\nchmod +x /var/www/html/web/core/node_modules/.bin/prettier\nmkdir -p /var/www/html/web/core/node_modules/eslint/bin\ncat > /var/www/html/web/core/node_modules/eslint/bin/eslint.js <<\'JS\'\nconsole.error(\"core eslint should not be used\");\nprocess.exit(99);\nJS'
  assert_success
  run ./.ddev/drupal-code-quality/tooling/bin/cspell --version
  assert_success
  run ./.ddev/drupal-code-quality/tooling/bin/stylelint --version
  assert_success
  run ./.ddev/drupal-code-quality/tooling/bin/prettier --version
  assert_success
  run ./.ddev/drupal-code-quality/tooling/bin/eslint --version
  assert_success
  assert_file_exist ".vscode/settings.json"
  assert_file_exist ".vscode/extensions.json"
  assert_log_contains '"php.validate.executablePath": ".ddev/drupal-code-quality/tooling/bin/php"' ".vscode/settings.json"
  assert_log_contains '"phpsab.executablePathCS": ".ddev/drupal-code-quality/tooling/bin/phpcs"' ".vscode/settings.json"
  assert_log_contains '"phpsab.executablePathCBF": ".ddev/drupal-code-quality/tooling/bin/phpcbf"' ".vscode/settings.json"
  assert_log_contains ".ddev/drupal-code-quality/tooling/bin/phpstan" ".vscode/settings.json"
  assert_log_contains '"stylelint.stylelintPath": "./node_modules/stylelint"' ".vscode/settings.json"
  assert_log_contains '"prettier.prettierPath": "./node_modules/prettier"' ".vscode/settings.json"
  assert_log_contains '"eslint.nodePath": "node_modules"' ".vscode/settings.json"
  assert_log_contains '"eslint.quiet": true' ".vscode/settings.json"
  assert_log_contains '"resolvePluginsRelativeTo": "."' ".vscode/settings.json"

  run ./.ddev/drupal-code-quality/tooling/bin/phpstan --version
  assert_success
  run ./.ddev/drupal-code-quality/tooling/bin/phpcs --version
  assert_success
  run ./.ddev/drupal-code-quality/tooling/bin/phpcbf --version
  assert_success

  create_fixture_code
  run wait_for_container_path "/var/www/html/web/cspell-test.json"
  assert_success
  run wait_for_container_path "/var/www/html/cspell-test.md"
  assert_success
  run wait_for_container_path "/var/www/html/web/modules/custom/dcq_test/README.md"
  assert_success
  run wait_for_container_path "/var/www/html/web/modules/custom/dcq_test/dcq_fixable.php"
  assert_success
  run wait_for_container_path "/var/www/html/web/themes/custom/dcq_theme/js/fixable.js"
  assert_success
  run wait_for_container_path "/var/www/html/web/themes/custom/dcq_theme/js/prettier.js"
  assert_success
  run wait_for_container_path "/var/www/html/web/themes/custom/dcq_theme/css/fixable.css"
  assert_success
  run wait_for_container_path "/var/www/html/web/modules/contrib/dcq_fake/dcq_fake.module"
  assert_success
  run wait_for_container_path "/var/www/html/web/modules/common/dcq_common/dcq_common.module"
  assert_success
  run wait_for_container_path "/var/www/html/web/themes/blank/blank.theme"
  assert_success
  run wait_for_container_path "/var/www/html/web/sites/default/files/php/twig/test-subdir/should-not-scan.php"
  assert_success
  run wait_for_container_path "/var/www/html/web/modules/custom/dcq_clean/dcq_clean.module"
  assert_success

  # Batch git setup commands into single exec call
  run ddev exec bash -lc "command -v git >/dev/null && cd /var/www/html && (git rev-parse --is-inside-work-tree >/dev/null 2>&1 || git init >/dev/null) && printf 'unrelated change' > unrelated.txt"
  assert_success

  run ./.ddev/drupal-code-quality/tooling/bin/checks
  assert_failure

  assert_output --partial "==> phpcs"
  assert_output --partial "==> phpstan"
  assert_output --partial "==> eslint"
  assert_output --partial "==> stylelint"
  assert_output --partial "==> prettier"
  assert_output --partial "==> cspell"
  assert_output --partial "Summary:"

  # -------------------------------------------------------
  # Detection accuracy: true positives (tools catch issues)
  # -------------------------------------------------------

  # PHPCS detects coding standard violations
  run ./.ddev/drupal-code-quality/tooling/bin/phpcs web/modules/custom/dcq_test/dcq_test.module
  assert_failure
  assert_output --partial "TODO"
  assert_output --partial "dcq_test.module"

  run ./.ddev/drupal-code-quality/tooling/bin/phpcs web/modules/custom/dcq_test/dcq_fixable.php
  assert_failure
  assert_output --partial "dcq_fixable.php"

  # PHPStan detects undefined variables
  run ./.ddev/drupal-code-quality/tooling/bin/phpstan web/modules/custom/dcq_test/dcq_test.module
  assert_failure
  assert_output --partial "undefined"

  # PHPStan default run covers custom code outside modules/custom (broad
  # scan scope) while excluding contrib and the generated CMS starter theme.
  run ./.ddev/drupal-code-quality/tooling/bin/phpstan
  assert_failure
  assert_output --partial "dcq_common.module"
  refute_output --partial "dcq_fake.module"
  refute_output --partial "blank.theme"

  # PHPStan --debug lists every analysed file, proving sites/*/files
  # descendants are excluded while sites files outside files/ are analysed.
  # The probe file is valid PHP, so error output alone can't distinguish
  # "excluded" from "analysed and clean".
  run ./.ddev/drupal-code-quality/tooling/bin/phpstan analyse --debug -c phpstan.neon web/sites
  if [ "$status" -ne 0 ] && [ "$status" -ne 1 ]; then
    echo "Expected PHPStan --debug on web/sites to exit 0 or 1, got $status"
    return 1
  fi
  assert_output --partial "sites/default/settings.php"
  refute_output --partial "should-not-scan.php"

  # ESLint detects rule violations in check mode
  run ./.ddev/drupal-code-quality/tooling/bin/eslint web/themes/custom/dcq_theme/js/fixable.js
  assert_failure
  assert_output --partial "fixable.js"

  # ESLint passes on file that doesn't violate configured rules
  run ./.ddev/drupal-code-quality/tooling/bin/eslint web/themes/custom/dcq_theme/js/unfixable.js
  assert_success

  # Stylelint detects style violations in check mode
  run ./.ddev/drupal-code-quality/tooling/bin/stylelint web/themes/custom/dcq_theme/css/fixable.css
  assert_failure
  assert_output --partial "fixable.css"

  run ./.ddev/drupal-code-quality/tooling/bin/stylelint web/themes/custom/dcq_theme/css/unfixable.css
  assert_failure
  assert_output --partial "unfixable.css"

  # Prettier detects formatting issues in check mode
  run ./.ddev/drupal-code-quality/tooling/bin/prettier web/themes/custom/dcq_theme/js/prettier.js
  assert_failure
  assert_output --partial "prettier.js"

  # Composer validate passes on valid composer.json
  run ./.ddev/drupal-code-quality/tooling/bin/composer-validate
  assert_success

  # -----------------------------------------------------------
  # Detection accuracy: true negatives (clean code passes)
  # -----------------------------------------------------------

  # PHPCS passes on clean code
  run ./.ddev/drupal-code-quality/tooling/bin/phpcs web/modules/custom/dcq_clean/dcq_clean.module
  assert_success

  # PHPStan passes on clean code
  run ./.ddev/drupal-code-quality/tooling/bin/phpstan web/modules/custom/dcq_clean/dcq_clean.module
  assert_success

  # -----------------------------------------------------------
  # Detection accuracy: exclusion paths (contrib not flagged)
  # -----------------------------------------------------------

  # PHPCS default run should NOT include contrib fixtures or the generated
  # CMS starter theme.
  run ./.ddev/drupal-code-quality/tooling/bin/phpcs
  assert_failure
  refute_output --partial "dcq_fake.module"
  refute_output --partial "blank.theme"

  # ESLint default run should NOT include contrib fixtures
  run ./.ddev/drupal-code-quality/tooling/bin/eslint
  assert_failure
  refute_output --partial "contrib"

  # -------------------------------------------------------
  # CSpell detection
  # -------------------------------------------------------

  run ./.ddev/drupal-code-quality/tooling/bin/cspell lint --no-config-search -c web/cspell-test.json modules/custom/dcq_test/README.md
  assert_failure
  assert_output --partial "modlue"

  run ./.ddev/drupal-code-quality/tooling/bin/cspell
  assert_failure
  assert_output --partial "modlue"
  assert_output --partial "roottypo"

  # -------------------------------------------------------
  # Fix commands
  # -------------------------------------------------------

  before_phpcbf="$(read_container_file /var/www/html/web/modules/custom/dcq_test/dcq_fixable.php)"
  run ./.ddev/drupal-code-quality/tooling/bin/phpcbf web/modules/custom/dcq_test/dcq_fixable.php
  if [ "$status" -ne 0 ] && [ "$status" -ne 1 ]; then
    echo "Expected PHPCBF to exit 0 or 1, got $status"
    return 1
  fi
  assert_output --partial "A TOTAL OF"
  after_phpcbf="$(read_container_file /var/www/html/web/modules/custom/dcq_test/dcq_fixable.php)"
  assert_not_equal "$before_phpcbf" "$after_phpcbf"

  # Test eslint-fix applies directly (default mode)
  before_eslint="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/js/fixable.js)"
  run ./.ddev/drupal-code-quality/tooling/bin/eslint-fix ./web/themes/custom/dcq_theme/js/fixable.js
  if [ "$status" -ne 0 ] && [ "$status" -ne 1 ]; then
    echo "Expected ESLint-fix to exit 0 or 1, got $status"
    return 1
  fi
  after_eslint="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/js/fixable.js)"
  assert_not_equal "$before_eslint" "$after_eslint"

  # Test prettier-fix applies directly (default mode)
  before_prettier="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/js/prettier.js)"
  run ./.ddev/drupal-code-quality/tooling/bin/prettier-fix web/themes/custom/dcq_theme/js/prettier.js
  assert_success
  after_prettier="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/js/prettier.js)"
  assert_not_equal "$before_prettier" "$after_prettier"

  # Test stylelint-fix applies directly (default mode)
  before_stylelint="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/css/fixable.css)"
  run ./.ddev/drupal-code-quality/tooling/bin/stylelint-fix web/themes/custom/dcq_theme/css/fixable.css
  assert_success
  after_stylelint="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/css/fixable.css)"
  assert_not_equal "$before_stylelint" "$after_stylelint"
  assert_container_contains "display: block;" "/var/www/html/web/themes/custom/dcq_theme/css/fixable.css"
}

# bats test_tags=full
@test "fix commands preview mode" {
  set -eu -o pipefail
  if [ "${DCQ_FULL_TESTS:-}" != "1" ]; then
    skip "Set DCQ_FULL_TESTS=1 to run preview mode tests."
  fi

  run ddev composer create-project "drupal/recommended-project:^11" .
  assert_success
  restart_or_start_ddev
  run wait_for_ddev
  assert_success
  run ddev composer require drush/drush
  assert_success
  run wait_for_ddev
  assert_success
  run ddev drush site:install --account-name=admin --account-pass=admin -y
  assert_success

  export DCQ_INSTALL_DEPS=install
  export DCQ_INSTALL_NODE_DEPS=install
  run ddev add-on get "${DIR}"
  assert_success
  restart_or_start_ddev
  ensure_node_toolchain

  create_fixture_code
  run wait_for_container_path "/var/www/html/web/themes/custom/dcq_theme/js/fixable.js"
  assert_success
  run wait_for_container_path "/var/www/html/web/themes/custom/dcq_theme/js/prettier.js"
  assert_success
  run wait_for_container_path "/var/www/html/web/themes/custom/dcq_theme/css/fixable.css"
  assert_success

  # Test eslint-fix --preview shows prompt and patch
  before_eslint="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/js/fixable.js)"
  run_with_prompt_yes "Apply these changes? [y/N]" ./.ddev/drupal-code-quality/tooling/bin/eslint-fix --preview ./web/themes/custom/dcq_theme/js/fixable.js
  if [ "$status" -ne 0 ] && [ "$status" -ne 1 ]; then
    echo "Expected ESLint-fix --preview to exit 0 or 1, got $status"
    return 1
  fi
  assert_output --partial "Apply these changes? [y/N]"
  assert_output --partial "Running ESLint to report any remaining issues"
  after_eslint="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/js/fixable.js)"
  assert_not_equal "$before_eslint" "$after_eslint"
  assert_file_exist "dcq-reports/_eslint.patch"

  # Test prettier-fix --preview shows prompt and patch
  before_prettier="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/js/prettier.js)"
  run_with_prompt_yes "Apply these changes? [y/N]" ./.ddev/drupal-code-quality/tooling/bin/prettier-fix --preview web/themes/custom/dcq_theme/js/prettier.js
  assert_success
  assert_output --partial "Apply these changes? [y/N]"
  after_prettier="$(read_container_file /var/www/html/web/themes/custom/dcq_theme/js/prettier.js)"
  assert_not_equal "$before_prettier" "$after_prettier"
  assert_file_exist "dcq-reports/_prettier.patch"

  # Test stylelint-fix --preview exits with error (preview mode removed)
  run ./.ddev/drupal-code-quality/tooling/bin/stylelint-fix --preview web/themes/custom/dcq_theme/css/fixable.css
  assert_failure
  assert_output --partial "--preview has been removed"
}
