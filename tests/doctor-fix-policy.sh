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

# Keep the expected policy explicit: every registered callback must be listed
# exactly once in one of these groups, so new registrations require review.
expected_destructive_callbacks=(
  _fix_ai_install
  _fix_apt_cache
  _fix_broken_symlinks
  _fix_disk_cleanup
  _fix_npm_cache
  _fix_pip_cache
  _fix_pip_check
  _fix_proot_ubuntu
  _fix_pycache
  _fix_script_symlinks
  _fix_ssh_key
)
expected_safe_callbacks=(
  _fix_apt_update
  _fix_banner
  _fix_dpkg
  _fix_keyring
  _fix_locale
  _fix_mirror
  _fix_mkdir
  _fix_mkdir_single
  _fix_npm_prefix
  _fix_npm_shebangs
  _fix_pg_init
  _fix_pg_install
  _fix_pg_start
  _fix_pip
  _fix_pkg_install
  _fix_psutil
  _fix_script_missing
  _fix_script_perms
  _fix_script_shebangs
  _fix_script_stale
  _fix_shell_syntax
  _fix_storage
  _fix_symlinks
  _fix_url_quote_magic
  _fix_zombies
)

registration_count=$(grep -c 'fix_callbacks+=' "$ROOT_DIR/karnel/cli/commands/doctor.sh" || true)
parsed_registration_count=$(sed -nE \
  's/^[[:space:]]*fix_callbacks\+=\("(_fix_[[:alnum:]_]+)"\)[[:space:]]*$/\1/p' \
  "$ROOT_DIR/karnel/cli/commands/doctor.sh" | wc -l | tr -d ' ')
if [[ "$registration_count" -ne "$parsed_registration_count" ]]; then
  printf 'FAIL: parsed %s of %s doctor --fix callback registrations\n' \
    "$parsed_registration_count" "$registration_count" >&2
  exit 1
fi

mapfile -t registered_callbacks < <(
  sed -nE \
    's/^[[:space:]]*fix_callbacks\+=\("(_fix_[[:alnum:]_]+)"\)[[:space:]]*$/\1/p' \
    "$ROOT_DIR/karnel/cli/commands/doctor.sh" | sort -u
)
mapfile -t expected_callbacks < <(
  printf '%s\n' "${expected_destructive_callbacks[@]}" "${expected_safe_callbacks[@]}" | sort -u
)
if ! diff -u \
  <(printf '%s\n' "${expected_callbacks[@]}") \
  <(printf '%s\n' "${registered_callbacks[@]}"); then
  printf 'FAIL: doctor --fix callback registrations changed; review the policy table above\n' >&2
  exit 1
fi

for callback in "${expected_destructive_callbacks[@]}"; do
  assert_destructive "$callback"
done
for callback in "${expected_safe_callbacks[@]}"; do
  assert_not_destructive "$callback"
done
printf 'ok - all %s registered doctor --fix callbacks match the destructive/safe policy\n' \
  "${#registered_callbacks[@]}"

assert_destructive _fix_script_symlinks
assert_destructive _fix_ssh_key
assert_not_destructive _fix_script_perms
printf 'ok - doctor symlink fix requires explicit confirmation\n'
