#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# doctor.sh's imports are unnecessary for the pure fix-policy helper.
import() { :; }
# shellcheck source=../karnel/cli/commands/doctor.sh
source "$ROOT_DIR/karnel/cli/commands/doctor.sh"

assert_destructive() {
  local callback="$1"
  if ! _doctor_fix_is_destructive "$callback"; then
    printf 'FAIL: %s must require explicit confirmation in doctor --fix\n' "$callback" >&2
    return 1
  fi
}

assert_not_destructive() {
  local callback="$1"
  if _doctor_fix_is_destructive "$callback"; then
    printf 'FAIL: %s should remain auto-applicable\n' "$callback" >&2
    return 1
  fi
}

assert_destructive _fix_script_symlinks
assert_destructive _fix_ssh_key
assert_not_destructive _fix_script_perms
printf 'ok - doctor symlink fix requires explicit confirmation\n'
