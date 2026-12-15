#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT
export HOME="$TEST_ROOT/home"
export KARNEL_CACHE="$TEST_ROOT/cache"
mkdir -p "$HOME" "$KARNEL_CACHE"

import() { :; }
# shellcheck source=../karnel/modules/shell.sh
source "$ROOT_DIR/karnel/modules/shell.sh"

warnings=()
test_base_status=0
test_oh_my_zsh_status=0
test_plugin_status=0

separator() { :; }
box() { :; }
log_info() { :; }
log_success() { :; }
log_error() { :; }
log_warn() { warnings+=("$*"); }
loading() { local label="$1"; shift; "$@"; }
install_termux_packages() { return "$test_base_status"; }
install_oh_my_zsh() { return "$test_oh_my_zsh_status"; }
_install_shell_plugins_wrapper() { return "$test_plugin_status"; }
setup_zsh_aliases() { :; }
setup_shell_env() { :; }
setupPersistentSession() { :; }

run_case() {
  local name="$1" base_status="$2" omz_status="$3" plugin_status="$4"
  local expected_rc="$5" expected_plugin_warning="$6" actual_rc message
  local plugin_warning=0 summary_warning=0

  test_base_status="$base_status"
  test_oh_my_zsh_status="$omz_status"
  test_plugin_status="$plugin_status"
  warnings=()

  if install_shell >/dev/null; then
    actual_rc=0
  else
    actual_rc=$?
  fi
  if [[ "$actual_rc" -ne "$expected_rc" ]]; then
    printf 'Expected %s to return %s, got %s\n' "$name" "$expected_rc" "$actual_rc" >&2
    return 1
  fi

  for message in "${warnings[@]}"; do
    [[ "$message" == *"ZSH plugin(s) failed to install"* ]] && plugin_warning=1
    [[ "$message" == *"ZSH shell environment setup completed with failures"* ]] && summary_warning=1
  done
  if [[ "$plugin_warning" -ne "$expected_plugin_warning" ]]; then
    printf 'Unexpected plugin warning for %s\n' "$name" >&2
    return 1
  fi
  if [[ "$expected_rc" -eq 0 ]]; then
    [[ "$summary_warning" -eq 0 ]] || return 1
  else
    [[ "$summary_warning" -eq 1 ]] || return 1
  fi
  printf 'ok - %s\n' "$name"
}

run_case "base package failure is not blamed on plugins" 1 0 0 1 0
run_case "Oh My Zsh failure is not blamed on plugins" 0 1 0 1 0
run_case "plugin failure keeps its specific warning" 0 0 1 1 1
run_case "successful install has no failure summary" 0 0 0 0 0
printf 'Shell install summary: 4 scenarios passed\n'
