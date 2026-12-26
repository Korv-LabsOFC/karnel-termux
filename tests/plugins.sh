#!/usr/bin/env bash
set -eo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d)
TEST_REMOTES="$TEST_ROOT/remotes"
TEST_REGISTRY="$TEST_ROOT/registry.json"
TEST_NETWORK_DOWN=0
TESTS_RUN=0
TESTS_FAILED=0

cleanup() {
  rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT

export HOME="$TEST_ROOT/home"
export XDG_DATA_HOME="$TEST_ROOT/data"
export KARNEL_PATH="$ROOT_DIR/karnel"
mkdir -p "$HOME" "$TEST_REMOTES"

source "$KARNEL_PATH/utils/bootstrap.sh"
source "$KARNEL_PATH/utils/env.sh"
source "$KARNEL_PATH/utils/colors.sh"
source "$KARNEL_PATH/utils/log.sh"
source "$KARNEL_PATH/tools/plugins/install.sh"
source "$KARNEL_PATH/cli/karnel.sh"
source "$KARNEL_PATH/cli/commands/plugin.sh"

_plugin_fetch_registry() {
  local destination="$1"

  if [[ "$TEST_NETWORK_DOWN" == "1" ]]; then
    log_error "Test registry is unavailable."
    return 1
  fi
  cp -- "$TEST_REGISTRY" "$destination"
  _plugin_validate_registry "$destination"
}

_plugin_clone_repository() {
  local repo="$1"
  local ref="$2"
  local destination="$3"
  local source="$TEST_REMOTES/$repo"

  [[ -d "$source" ]] || {
    log_error "Test repository does not exist: $repo"
    return 1
  }
  if [[ -n "$ref" ]]; then
    _plugin_git_with_timeout clone clone --quiet --depth=1 --branch "$ref" "file://$source" "$destination"
  else
    _plugin_git_with_timeout clone clone --quiet --depth=1 "file://$source" "$destination"
  fi
}

_plugin_confirm_unsafe() {
  return 0
}

assert_true() {
  local message="$1"
  shift

  if "$@"; then
    return 0
  fi
  printf 'Assertion failed: %s\n' "$message" >&2
  return 1
}

assert_equals() {
  local expected="$1"
  local actual="$2"
  local message="$3"

  if [[ "$expected" == "$actual" ]]; then
    return 0
  fi
  printf 'Assertion failed: %s (expected %q, got %q)\n' "$message" "$expected" "$actual" >&2
  return 1
}

assert_no_live_process_group() {
  local pgid="$1" attempt proc_stat stat_line proc_rest state process_group live

  for ((attempt = 0; attempt < 40; attempt++)); do
    live=0
    for proc_stat in /proc/[0-9]*/stat; do
      [[ -r "$proc_stat" ]] || continue
      IFS= read -r stat_line <"$proc_stat" || continue
      proc_rest="${stat_line##*) }"
      read -r state _ process_group _ <<<"$proc_rest"
      if [[ "$process_group" == "$pgid" && "$state" != "Z" ]]; then
        live=1
        break
      fi
    done
    ((live == 0)) && return 0
    sleep 0.05
  done
  return 1
}

run_test() {
  local name="$1"
  shift
  TESTS_RUN=$((TESTS_RUN + 1))

  local rc=0 errexit_was_on=0
  [[ $- == *e* ]] && errexit_was_on=1
  set +e
  ( set -e; "$@" )
  rc=$?
  if (( errexit_was_on )); then set -e; fi
  if (( rc == 0 )); then
    printf 'ok - %s\n' "$name"
  else
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf 'not ok - %s\n' "$name" >&2
  fi
}

reset_state() {
  rm -rf -- "$TEST_ROOT/plugins"
  mkdir -p "$TEST_ROOT/plugins"
  PLUGINS_DIR="$TEST_ROOT/plugins"
  TEST_NETWORK_DOWN=0
  write_registry
}

write_registry() {
  local plugins='[]'
  local entry

  if (( $# > 0 )); then
    plugins="$(printf '%s\n' "$@" | jq -cs '.')"
  fi
  jq -n --argjson plugins "$plugins" '{schemaVersion: 1, description: "Test approved registry", plugins: $plugins}' >"$TEST_REGISTRY"
}

write_plugin_files() {
  local plugin_dir="$1"
  local name="$2"
  local version="$3"
  local command_name="$4"
  local message="$5"
  local exit_code="$6"
  local manifest="$plugin_dir/karnel-plugin.json"
  local checksum

  mkdir -p "$plugin_dir/commands"
  printf "%s_main() {\n  printf '%%s\\n' '%s'\n  return %s\n}\n" "$command_name" "$message" "$exit_code" >"$plugin_dir/commands/$command_name.sh"
  printf '%s\n' 'MIT License' >"$plugin_dir/LICENSE"
  jq -n \
    --arg name "$name" \
    --arg version "$version" \
    --arg command "$command_name" \
    --arg minimum "$KARNEL_VERSION" \
    '{schemaVersion: 1, name: $name, version: $version, description: ("Test plugin " + $name), commands: [$command], minKarnelVersion: $minimum, license: "MIT", capabilities: []}' >"$manifest"
  checksum="$(_plugin_payload_checksum "$plugin_dir")"
  jq --arg checksum "$checksum" '. + {checksum: $checksum}' "$manifest" >"$manifest.tmp"
  mv -- "$manifest.tmp" "$manifest"
}

refresh_payload_checksum() {
  local plugin_dir="$1"
  local manifest="$plugin_dir/karnel-plugin.json"
  local checksum

  checksum="$(_plugin_payload_checksum "$plugin_dir")"
  jq --arg checksum "$checksum" '.checksum = $checksum' "$manifest" >"$manifest.tmp"
  mv -- "$manifest.tmp" "$manifest"
}

create_plugin_repo() {
  local owner="$1"
  local repo="$2"
  local name="$3"
  local version="$4"
  local command_name="$5"
  local message="$6"
  local exit_code="$7"
  local plugin_dir="$TEST_REMOTES/$owner/$repo"

  mkdir -p "$plugin_dir"
  git init --quiet -b main "$plugin_dir"
  git -C "$plugin_dir" config user.email "tests@example.invalid"
  git -C "$plugin_dir" config user.name "Karnel Tests"
  write_plugin_files "$plugin_dir" "$name" "$version" "$command_name" "$message" "$exit_code"
  git -C "$plugin_dir" add .
  git -C "$plugin_dir" commit --quiet -m "initial plugin"
}

update_plugin_repo() {
  local owner="$1"
  local repo="$2"
  local name="$3"
  local version="$4"
  local command_name="$5"
  local message="$6"
  local exit_code="$7"
  local plugin_dir="$TEST_REMOTES/$owner/$repo"

  write_plugin_files "$plugin_dir" "$name" "$version" "$command_name" "$message" "$exit_code"
  git -C "$plugin_dir" add .
  git -C "$plugin_dir" commit --quiet -m "update plugin"
}

registry_entry() {
  local owner="$1"
  local repo="$2"
  local manifest="$TEST_REMOTES/$owner/$repo/karnel-plugin.json"

  jq -c --arg repo "$owner/$repo" '
    {
      name,
      repo: $repo,
      ref: "main",
      version,
      description,
      commands,
      minKarnelVersion,
      license,
      checksum,
      capabilities
    }
  ' "$manifest"
}

registry_entry_at_path() {
  local owner="$1"
  local repo="$2"
  local relative_path="$3"
  local manifest="$TEST_REMOTES/$owner/$repo/$relative_path/karnel-plugin.json"

  jq -c --arg repo "$owner/$repo" --arg path "$relative_path" '
    {
      name,
      repo: $repo,
      ref: "main",
      path: $path,
      version,
      description,
      commands,
      minKarnelVersion,
      license,
      checksum,
      capabilities
    }
  ' "$manifest"
}

registry_entry_for_invalid_source() {
  local name="$1"
  local owner="$2"
  local repo="$3"
  local command_name="$4"

  jq -cn \
    --arg name "$name" \
    --arg repo "$owner/$repo" \
    --arg command "$command_name" \
    --arg minimum "$KARNEL_VERSION" \
    '{name: $name, repo: $repo, ref: "main", version: "1.0.0", description: "Invalid source fixture", commands: [$command], minKarnelVersion: $minimum, license: "MIT", checksum: "sha256:0000000000000000000000000000000000000000000000000000000000000000", capabilities: []}'
}

test_registry_multiline_search_and_empty_registry() {
  reset_state
  create_plugin_repo registry search search-plugin 1.0.0 registry-search registry-ok 0
  local entry output
  entry="$(registry_entry registry search)"
  write_registry "$entry"

  output="$(karnel_main plugin search --command registry-search --compatible)"
  [[ "$output" == *"search-plugin"* ]] || return 1
  [[ "$output" == *"karnel plugin install search-plugin"* ]] || return 1

  write_registry
  output="$(karnel_main plugin search)"
  [[ "$output" == *"No plugins match"* ]]
}

test_valid_install_and_dispatch() {
  reset_state
  create_plugin_repo trusted valid valid-plugin 1.0.0 valid-command installed-ok 0
  write_registry "$(registry_entry trusted valid)"

  karnel_main plugin install valid-plugin >/dev/null
  assert_true "valid plugin directory exists" test -d "$PLUGINS_DIR/valid-plugin"
  assert_true "metadata exists" test -f "$PLUGINS_DIR/valid-plugin/.karnel-install.json"

  local output
  output="$(karnel_main valid-command)"
  [[ "$output" == "installed-ok" ]]
}

test_official_style_plugin_from_subdirectory() {
  reset_state
  local owner="israelmarques1024-dotcom"
  local repo="karnel-plugins"
  local source="$TEST_REMOTES/$owner/$repo"
  local output

  mkdir -p "$source/plugins/karnel-hello"
  git init --quiet -b main "$source"
  git -C "$source" config user.email "tests@example.invalid"
  git -C "$source" config user.name "Karnel Tests"
  write_plugin_files "$source/plugins/karnel-hello" karnel-hello 1.0.0 karnel-hello "Hello from the official Karnel plugin." 0
  git -C "$source" add .
  git -C "$source" commit --quiet -m "official plugin fixture"
  write_registry "$(registry_entry_at_path "$owner" "$repo" "plugins/karnel-hello")"

  karnel_main plugin install karnel-hello >/dev/null
  output="$(karnel_main karnel-hello)"
  [[ "$output" == "Hello from the official Karnel plugin." ]]
}

test_missing_and_malformed_manifests_leave_no_residue() {
  reset_state
  local missing="$TEST_REMOTES/bad/missing"
  local malformed="$TEST_REMOTES/bad/malformed"
  mkdir -p "$missing" "$malformed"
  git init --quiet -b main "$missing"
  git -C "$missing" config user.email "tests@example.invalid"
  git -C "$missing" config user.name "Karnel Tests"
  printf '%s\n' 'placeholder' >"$missing/README.md"
  git -C "$missing" add .
  git -C "$missing" commit --quiet -m "missing manifest"

  git init --quiet -b main "$malformed"
  git -C "$malformed" config user.email "tests@example.invalid"
  git -C "$malformed" config user.name "Karnel Tests"
  mkdir -p "$malformed/commands"
  printf '%s\n' '{bad json' >"$malformed/karnel-plugin.json"
  printf '%s\n' 'MIT License' >"$malformed/LICENSE"
  git -C "$malformed" add .
  git -C "$malformed" commit --quiet -m "malformed manifest"

  write_registry \
    "$(registry_entry_for_invalid_source missing-plugin bad missing missing-command)" \
    "$(registry_entry_for_invalid_source malformed-plugin bad malformed malformed-command)"
  if install_plugin missing-plugin >/dev/null 2>&1; then
    return 1
  fi
  if install_plugin malformed-plugin >/dev/null 2>&1; then
    return 1
  fi
  [[ ! -e "$PLUGINS_DIR/missing-plugin" && ! -e "$PLUGINS_DIR/malformed-plugin" ]] || return 1
  ! compgen -G "$PLUGINS_DIR/.karnel-plugin.*" >/dev/null
}

test_schema_integrity_compatibility_handlers_symlinks_and_native_collisions_are_rejected() {
  reset_state
  create_plugin_repo invalid schema schema-plugin 1.0.0 schema-command schema 0
  jq '. + {unexpected: true}' "$TEST_REMOTES/invalid/schema/karnel-plugin.json" >"$TEST_REMOTES/invalid/schema/karnel-plugin.json.tmp"
  mv -- "$TEST_REMOTES/invalid/schema/karnel-plugin.json.tmp" "$TEST_REMOTES/invalid/schema/karnel-plugin.json"
  git -C "$TEST_REMOTES/invalid/schema" add karnel-plugin.json
  git -C "$TEST_REMOTES/invalid/schema" commit --quiet -m "unknown manifest field"

  create_plugin_repo invalid symlink symlink-plugin 1.0.0 symlink-command symlink 0
  local outside="$TEST_ROOT/outside-command"
  printf '%s\n' 'outside' >"$outside"
  rm -- "$TEST_REMOTES/invalid/symlink/commands/symlink-command.sh"
  ln -s "$outside" "$TEST_REMOTES/invalid/symlink/commands/symlink-command.sh"
  git -C "$TEST_REMOTES/invalid/symlink" add -A
  git -C "$TEST_REMOTES/invalid/symlink" commit --quiet -m "escaping command symlink"

  create_plugin_repo invalid incompatible incompatible-plugin 1.0.0 incompatible-command incompatible 0
  jq '.minKarnelVersion = "99.0.0"' "$TEST_REMOTES/invalid/incompatible/karnel-plugin.json" >"$TEST_REMOTES/invalid/incompatible/karnel-plugin.json.tmp"
  mv -- "$TEST_REMOTES/invalid/incompatible/karnel-plugin.json.tmp" "$TEST_REMOTES/invalid/incompatible/karnel-plugin.json"
  git -C "$TEST_REMOTES/invalid/incompatible" add karnel-plugin.json
  git -C "$TEST_REMOTES/invalid/incompatible" commit --quiet -m "incompatible plugin"

  create_plugin_repo invalid checksum checksum-plugin 1.0.0 checksum-command checksum 0
  jq '.checksum = "sha256:0000000000000000000000000000000000000000000000000000000000000000"' "$TEST_REMOTES/invalid/checksum/karnel-plugin.json" >"$TEST_REMOTES/invalid/checksum/karnel-plugin.json.tmp"
  mv -- "$TEST_REMOTES/invalid/checksum/karnel-plugin.json.tmp" "$TEST_REMOTES/invalid/checksum/karnel-plugin.json"
  git -C "$TEST_REMOTES/invalid/checksum" add karnel-plugin.json
  git -C "$TEST_REMOTES/invalid/checksum" commit --quiet -m "invalid checksum"

  create_plugin_repo invalid handler handler-plugin 1.0.0 handler-command handler 0
  printf '%s\n' 'wrong_handler() { return 0; }' >"$TEST_REMOTES/invalid/handler/commands/handler-command.sh"
  refresh_payload_checksum "$TEST_REMOTES/invalid/handler"
  git -C "$TEST_REMOTES/invalid/handler" add .
  git -C "$TEST_REMOTES/invalid/handler" commit --quiet -m "missing declared handler"

  create_plugin_repo invalid payload payload-plugin 1.0.0 payload-command payload 0
  mkdir -p "$TEST_REMOTES/invalid/payload/helpers"
  printf '%s\n' 'helper version one' >"$TEST_REMOTES/invalid/payload/helpers/shared.sh"
  refresh_payload_checksum "$TEST_REMOTES/invalid/payload"
  git -C "$TEST_REMOTES/invalid/payload" add .
  git -C "$TEST_REMOTES/invalid/payload" commit --quiet -m "add helper"
  printf '%s\n' 'helper version two' >"$TEST_REMOTES/invalid/payload/helpers/shared.sh"
  git -C "$TEST_REMOTES/invalid/payload" add helpers/shared.sh
  git -C "$TEST_REMOTES/invalid/payload" commit --quiet -m "modify unchecked helper"

  create_plugin_repo invalid native native-plugin 1.0.0 plugin native 0
  write_registry \
    "$(registry_entry invalid schema)" \
    "$(registry_entry invalid symlink)" \
    "$(registry_entry invalid incompatible)" \
    "$(registry_entry invalid checksum)" \
    "$(registry_entry invalid handler)" \
    "$(registry_entry invalid payload)" \
    "$(registry_entry invalid native)"

  if install_plugin schema-plugin >/dev/null 2>&1; then
    return 1
  fi
  if install_plugin symlink-plugin >/dev/null 2>&1; then
    return 1
  fi
  if install_plugin incompatible-plugin >/dev/null 2>&1; then
    return 1
  fi
  if install_plugin checksum-plugin >/dev/null 2>&1; then
    return 1
  fi
  if install_plugin handler-plugin >/dev/null 2>&1; then
    return 1
  fi
  if install_plugin payload-plugin >/dev/null 2>&1; then
    return 1
  fi
  if install_plugin native-plugin >/dev/null 2>&1; then
    return 1
  fi
  [[ ! -e "$PLUGINS_DIR/schema-plugin" && ! -e "$PLUGINS_DIR/symlink-plugin" && ! -e "$PLUGINS_DIR/incompatible-plugin" && ! -e "$PLUGINS_DIR/checksum-plugin" && ! -e "$PLUGINS_DIR/handler-plugin" && ! -e "$PLUGINS_DIR/payload-plugin" && ! -e "$PLUGINS_DIR/native-plugin" ]]
}

test_interrupted_replacement_and_legacy_reinstall_are_recovered() {
  reset_state
  create_plugin_repo legacy source legacy-plugin 1.0.0 legacy-command before 0
  write_registry "$(registry_entry legacy source)"
  install_plugin legacy-plugin >/dev/null

  mv -- "$PLUGINS_DIR/legacy-plugin" "$PLUGINS_DIR/.karnel-backup-legacy-plugin.interrupted"
  TEST_NETWORK_DOWN=1
  if update_plugin legacy-plugin >/dev/null 2>&1; then
    return 1
  fi
  TEST_NETWORK_DOWN=0
  [[ -d "$PLUGINS_DIR/legacy-plugin" && ! -e "$PLUGINS_DIR/.karnel-backup-legacy-plugin.interrupted" ]] || return 1

  rm -- "$PLUGINS_DIR/legacy-plugin/.karnel-install.json"
  jq '{name, version, description, commands: [], tools: []}' "$PLUGINS_DIR/legacy-plugin/karnel-plugin.json" >"$PLUGINS_DIR/legacy-plugin/karnel-plugin.json.tmp"
  mv -- "$PLUGINS_DIR/legacy-plugin/karnel-plugin.json.tmp" "$PLUGINS_DIR/legacy-plugin/karnel-plugin.json"
  git -C "$PLUGINS_DIR/legacy-plugin" remote set-url origin "https://github.com/legacy/source.git"
  if karnel_main reinstall plugin >/dev/null 2>&1; then
    return 1
  fi
  karnel_main reinstall plugin --unsafe >/dev/null
  [[ "$(jq -r '.source' "$PLUGINS_DIR/legacy-plugin/.karnel-install.json")" == "unsafe" ]]
}

test_active_operation_lock_prevents_concurrent_activation() {
  reset_state
  create_plugin_repo locking source locked-plugin 1.0.0 locked-command locked 0
  write_registry "$(registry_entry locking source)"
  mkdir "$PLUGINS_DIR/.karnel-lock-locked-plugin"
  printf '%s\n' "${BASHPID:-$$}" >"$PLUGINS_DIR/.karnel-lock-locked-plugin/pid"

  if install_plugin locked-plugin >/dev/null 2>&1; then
    return 1
  fi
  [[ ! -e "$PLUGINS_DIR/locked-plugin" ]] || return 1
  rm -rf -- "$PLUGINS_DIR/.karnel-lock-locked-plugin"
  install_plugin locked-plugin >/dev/null
  [[ -d "$PLUGINS_DIR/locked-plugin" ]]
}

test_active_operation_lock_prevents_removal() {
  reset_state
  create_plugin_repo locking removal removal-plugin 1.0.0 removal-command removal 0
  write_registry "$(registry_entry locking removal)"
  install_plugin removal-plugin >/dev/null
  mkdir "$PLUGINS_DIR/.karnel-lock-removal-plugin"
  printf '%s\n' "${BASHPID:-$$}" >"$PLUGINS_DIR/.karnel-lock-removal-plugin/pid"

  if uninstall_plugin removal-plugin >/dev/null 2>&1; then
    return 1
  fi
  [[ -d "$PLUGINS_DIR/removal-plugin" ]] || return 1

  rm -rf -- "$PLUGINS_DIR/.karnel-lock-removal-plugin"
  uninstall_plugin removal-plugin >/dev/null
  [[ ! -e "$PLUGINS_DIR/removal-plugin" ]]
}

test_stale_operation_locks_are_recovered() {
  reset_state
  local lock start lock_case

  for lock_case in empty orphan reused; do
    lock="$PLUGINS_DIR/.karnel-lock-stale-plugin"
    mkdir "$lock"
    case "$lock_case" in
      orphan) printf '%s\n' 99999999 >"$lock/pid" ;;
      reused)
        printf '%s\n' "${BASHPID:-$$}" >"$lock/pid"
        start="$(_karnel_process_start_time "${BASHPID:-$$}")" || return 1
        printf '%s\n' "$((start + 1))" >"$lock/start"
        ;;
    esac
    _plugin_acquire_plugin_lock stale-plugin || return 1
    _plugin_release_plugin_lock || return 1
  done
}

test_create_and_legacy_module_do_not_install_false_plugin() {
  reset_state
  local output
  output="$(karnel_main plugin create local-plugin)"
  [[ "$output" == *"scaffolded"* ]] || return 1
  [[ "$(karnel_main local-plugin)" == "Hello from local-plugin" ]] || return 1

  karnel_main plugin remove local-plugin >/dev/null
  output="$(karnel_main install plugin)"
  [[ "$output" == *"built in"* ]] || return 1
  ! compgen -G "$PLUGINS_DIR/*" >/dev/null
}

test_path_traversal_is_rejected() {
  reset_state
  local outside="$TEST_ROOT/outside"
  mkdir -p "$outside"
  printf '%s\n' keep >"$outside/marker"

  if install_plugin ../outside >/dev/null 2>&1; then
    return 1
  fi
  if _scaffold_plugin ../outside >/dev/null 2>&1; then
    return 1
  fi
  if uninstall_plugin ../outside >/dev/null 2>&1; then
    return 1
  fi
  [[ -f "$outside/marker" ]]
}

test_command_collisions_are_blocked() {
  reset_state
  create_plugin_repo collision first first-plugin 1.0.0 shared-command first 0
  create_plugin_repo collision second second-plugin 1.0.0 shared-command second 0
  write_registry "$(registry_entry collision first)" "$(registry_entry collision second)"

  install_plugin first-plugin >/dev/null
  if install_plugin second-plugin >/dev/null 2>&1; then
    return 1
  fi
  [[ -d "$PLUGINS_DIR/first-plugin" && ! -e "$PLUGINS_DIR/second-plugin" ]]
}

test_dispatch_preserves_plugin_exit_code() {
  reset_state
  create_plugin_repo dispatch failing failing-plugin 1.0.0 failing-command failure 42
  write_registry "$(registry_entry dispatch failing)"
  install_plugin failing-plugin >/dev/null

  local output status
  if output="$(karnel_main failing-command 2>&1)"; then
    status=0
  else
    status=$?
  fi
  assert_equals 42 "$status" "dispatcher preserves plugin exit code"
  [[ "$output" == *"failure"* && "$output" != *"Command not found"* ]]
}

test_update_and_reinstall_preserve_plugin_user_state() {
  reset_state
  create_plugin_repo lifecycle preferences preferences-plugin 1.0.0 preferences-command before 0
  write_registry "$(registry_entry lifecycle preferences)"
  install_plugin preferences-plugin >/dev/null
  karnel_main plugin disable preferences-plugin >/dev/null
  karnel_main plugin config preferences-plugin greeting preserved >/dev/null

  update_plugin_repo lifecycle preferences preferences-plugin 1.1.0 preferences-command after-update 0
  write_registry "$(registry_entry lifecycle preferences)"
  update_plugin preferences-plugin >/dev/null

  local metadata="$PLUGINS_DIR/preferences-plugin/.karnel-install.json"
  [[ "$(jq -r '.enabled' "$metadata")" == "false" ]] || return 1
  [[ "$(jq -r '.config.greeting' "$metadata")" == "preserved" ]] || return 1
  if _plugin_is_enabled "$PLUGINS_DIR/preferences-plugin"; then
    return 1
  fi

  update_plugin_repo lifecycle preferences preferences-plugin 1.2.0 preferences-command after-reinstall 0
  write_registry "$(registry_entry lifecycle preferences)"
  reinstall_plugin preferences-plugin >/dev/null

  [[ "$(jq -r '.enabled' "$metadata")" == "false" ]] || return 1
  [[ "$(jq -r '.config.greeting' "$metadata")" == "preserved" ]]
}

test_plugin_state_mutations_respect_active_operation_lock() {
  reset_state
  create_plugin_repo locking state locked-state-plugin 1.0.0 locked-state-command locked 0
  write_registry "$(registry_entry locking state)"
  install_plugin locked-state-plugin >/dev/null

  local metadata="$PLUGINS_DIR/locked-state-plugin/.karnel-install.json"
  local before
  before="$(cat "$metadata")"
  mkdir "$PLUGINS_DIR/.karnel-lock-locked-state-plugin"
  printf '%s\n' "${BASHPID:-$$}" >"$PLUGINS_DIR/.karnel-lock-locked-state-plugin/pid"

  if karnel_main plugin disable locked-state-plugin >/dev/null 2>&1; then
    return 1
  fi
  if karnel_main plugin enable locked-state-plugin >/dev/null 2>&1; then
    return 1
  fi
  if karnel_main plugin config locked-state-plugin greeting changed >/dev/null 2>&1; then
    return 1
  fi
  [[ "$(cat "$metadata")" == "$before" ]] || return 1

  rm -rf -- "$PLUGINS_DIR/.karnel-lock-locked-state-plugin"
  karnel_main plugin disable locked-state-plugin >/dev/null
  karnel_main plugin config locked-state-plugin greeting changed >/dev/null
  [[ "$(jq -r '.enabled' "$metadata")" == "false" && "$(jq -r '.config.greeting' "$metadata")" == "changed" ]]
}

test_update_is_atomic_and_records_new_commit() {
  reset_state
  create_plugin_repo lifecycle update update-plugin 1.0.0 update-command version-one 0
  write_registry "$(registry_entry lifecycle update)"
  install_plugin update-plugin >/dev/null
  local old_commit new_commit output
  old_commit="$(jq -r '.commit' "$PLUGINS_DIR/update-plugin/.karnel-install.json")"

  update_plugin_repo lifecycle update update-plugin 1.1.0 update-command version-two 0
  write_registry "$(registry_entry lifecycle update)"
  karnel_main plugin update update-plugin >/dev/null
  new_commit="$(jq -r '.commit' "$PLUGINS_DIR/update-plugin/.karnel-install.json")"
  output="$(karnel_main update-command)"

  [[ "$old_commit" != "$new_commit" ]] || return 1
  [[ "$(jq -r '.version' "$PLUGINS_DIR/update-plugin/karnel-plugin.json")" == "1.1.0" ]] || return 1
  [[ "$output" == "version-two" ]]
}

test_reinstall_uses_validated_replacement() {
  reset_state
  create_plugin_repo lifecycle reinstall reinstall-plugin 1.0.0 reinstall-command before-reinstall 0
  write_registry "$(registry_entry lifecycle reinstall)"
  install_plugin reinstall-plugin >/dev/null

  update_plugin_repo lifecycle reinstall reinstall-plugin 1.1.0 reinstall-command after-reinstall 0
  write_registry "$(registry_entry lifecycle reinstall)"
  reinstall_plugin reinstall-plugin >/dev/null

  [[ "$(jq -r '.version' "$PLUGINS_DIR/reinstall-plugin/karnel-plugin.json")" == "1.1.0" ]] || return 1
  [[ "$(karnel_main reinstall-command)" == "after-reinstall" ]]
}

test_secure_removal_and_symlink_guard() {
  reset_state
  create_plugin_repo remove safe removable-plugin 1.0.0 removable-command remove 0
  write_registry "$(registry_entry remove safe)"
  install_plugin removable-plugin >/dev/null
  karnel_main plugin remove removable-plugin >/dev/null
  [[ ! -e "$PLUGINS_DIR/removable-plugin" ]] || return 1

  local outside="$TEST_ROOT/removal-outside"
  mkdir -p "$outside"
  printf '%s\n' keep >"$outside/marker"
  ln -s "$outside" "$PLUGINS_DIR/trap-plugin"
  if uninstall_plugin trap-plugin >/dev/null 2>&1; then
    return 1
  fi
  [[ -f "$outside/marker" ]]
}

test_failed_update_rolls_back() {
  reset_state
  create_plugin_repo lifecycle rollback rollback-plugin 1.0.0 rollback-command stable 0
  write_registry "$(registry_entry lifecycle rollback)"
  install_plugin rollback-plugin >/dev/null

  printf '%s\n' '{invalid json' >"$TEST_REMOTES/lifecycle/rollback/karnel-plugin.json"
  git -C "$TEST_REMOTES/lifecycle/rollback" add karnel-plugin.json
  git -C "$TEST_REMOTES/lifecycle/rollback" commit --quiet -m "break manifest"
  if update_plugin rollback-plugin >/dev/null 2>&1; then
    return 1
  fi
  [[ "$(jq -r '.version' "$PLUGINS_DIR/rollback-plugin/karnel-plugin.json")" == "1.0.0" ]] || return 1
  [[ "$(karnel_main rollback-command)" == "stable" ]]
}

test_network_failure_and_unsafe_trust_gate() {
  reset_state
  create_plugin_repo arbitrary source arbitrary-plugin 1.0.0 arbitrary-command unsafe-ok 0
  write_registry

  if install_plugin arbitrary/source >/dev/null 2>&1; then
    return 1
  fi
  karnel_main plugin install arbitrary/source --unsafe >/dev/null
  [[ -d "$PLUGINS_DIR/arbitrary-plugin" ]] || return 1

  reset_state
  TEST_NETWORK_DOWN=1
  if karnel_main plugin search >/dev/null 2>&1; then
    return 1
  fi
  if install_plugin arbitrary-plugin >/dev/null 2>&1; then
    return 1
  fi
  [[ ! -e "$PLUGINS_DIR/arbitrary-plugin" ]]
}

test_clone_timeout_and_failure_clean_staging() {
  local fake_bin="$TEST_ROOT/fake-bin"
  local no_timeout_bin="$TEST_ROOT/no-timeout-bin"
  local real_git registry_entry new_commit old_commit output clone_pid helper_status child_pid clone_destination child_activity_before

  reset_state
  create_plugin_repo trusted clone-timeout clone-timeout-plugin 1.0.0 timeout-command stable 0
  write_registry "$(registry_entry trusted clone-timeout)"
  install_plugin clone-timeout-plugin >/dev/null || return 1
  old_commit="$(jq -r '.commit' "$PLUGINS_DIR/clone-timeout-plugin/.karnel-install.json")" || return 1
  update_plugin_repo trusted clone-timeout clone-timeout-plugin 1.1.0 timeout-command updated 0
  registry_entry="$(registry_entry trusted clone-timeout)" || return 1
  new_commit="$(git -C "$TEST_REMOTES/trusted/clone-timeout" rev-parse HEAD)" || return 1
  registry_entry="$(jq --arg commit "$new_commit" '. + {commit: $commit}' <<<"$registry_entry")" || return 1
  write_registry "$registry_entry"

  # Re-source the production helper in this test subshell so the GitHub URL can
  # be intercepted by the local stub without changing the production call path.
  source "$KARNEL_PATH/tools/plugins/install.sh"
  PLUGINS_DIR="$TEST_ROOT/plugins"
  # shellcheck disable=SC2317 # Called indirectly by update_plugin after sourcing the production helper.
  _plugin_fetch_registry() {
    local destination="$1"
    cp -- "$TEST_REGISTRY" "$destination"
    _plugin_validate_registry "$destination"
  }
  # Test-only observation at the production staging-cleanup boundary; the
  # production safe-removal helper still performs the actual deletion.
  # shellcheck disable=SC2317 # Called indirectly by _plugin_stage_and_install.
  _plugin_cleanup_staging() {
    local staging="$1"
    local git_group_id

    if [[ "${TEST_GIT_MODE:-}" == "clone_parent_term_child_ignores" ]]; then
      if git_group_id="$(cat "$TEST_GIT_PID_FILE")" && assert_no_live_process_group "$git_group_id"; then
        printf '%s\n' stopped >"$TEST_CLEANUP_PROCESS_STATE_FILE"
      else
        printf '%s\n' live >"$TEST_CLEANUP_PROCESS_STATE_FILE"
        log_error "Git process group was still active at staging cleanup."
      fi
    fi
    _plugin_safe_remove_path "$staging"
  }

  mkdir -p "$fake_bin" "$no_timeout_bin"
  real_git="$(command -v git)"
  cat >"$fake_bin/git" <<'EOF'
#!/usr/bin/env bash
git_operation=""
for arg in "$@"; do
  case "$arg" in
    clone | checkout)
      git_operation="$arg"
      break
      ;;
  esac
done
if [[ "$git_operation" == clone && "${TEST_GIT_MODE:-}" == clone_parent_term_child_ignores ]]; then
  clone_destination="${@: -1}"
  printf '%s\n' "$$" >"$TEST_GIT_PID_FILE"
  printf '%s\n' "$clone_destination" >"$TEST_CLONE_DESTINATION_FILE"
  (
    trap '' TERM
    while :; do
      mkdir -p -- "$clone_destination" || exit 1
      printf '%s\n' 'late child write' >>"$clone_destination/.child-writes"
      printf x >>"$TEST_CHILD_ACTIVITY_FILE"
      sleep 0.05
    done
  ) &
  child_pid="$!"
  printf '%s\n' "$child_pid" >"$TEST_GIT_CHILD_PID_FILE"
  trap 'exit 143' TERM
  wait "$child_pid"
fi
if [[ "$git_operation" == clone && "${TEST_GIT_MODE:-}" == clone_timeout ]]; then
  printf '%s\n' "$$" >"$TEST_GIT_PID_FILE"
  exec sleep 1000
fi
if [[ "$git_operation" == clone && "${TEST_GIT_MODE:-}" == clone_ignore_term ]]; then
  trap '' TERM
  printf '%s\n' "$$" >"$TEST_GIT_PID_FILE"
  exec sleep 1000
fi
if [[ "$git_operation" == checkout && "${TEST_GIT_MODE:-}" == checkout_timeout ]]; then
  : >"$TEST_CHECKOUT_FILE"
  printf '%s\n' "$$" >"$TEST_GIT_PID_FILE"
  exec sleep 1000
fi
if [[ "$git_operation" == clone && "${TEST_GIT_MODE:-}" == clone_failure ]]; then
  printf '%s\n' 'simulated git clone failure' >&2
  exit 42
fi
if [[ "$git_operation" == checkout ]]; then
  : >"$TEST_CHECKOUT_FILE"
fi
args=("$@")
for index in "${!args[@]}"; do
  if [[ "${args[$index]}" == "https://github.com/trusted/clone-timeout.git" ]]; then
    args[$index]="file://$TEST_REMOTE_ROOT/trusted/clone-timeout"
  fi
done
exec "$TEST_REAL_GIT" "${args[@]}"
EOF
  chmod +x "$fake_bin/git"
  export TEST_REAL_GIT="$real_git"
  export TEST_REMOTE_ROOT="$TEST_REMOTES"
  export TEST_GIT_PID_FILE="$TEST_ROOT/git.pid"
  export TEST_CHECKOUT_FILE="$TEST_ROOT/checkout-ran"
  export TEST_GIT_CHILD_PID_FILE="$TEST_ROOT/git-child.pid"
  export TEST_CLONE_DESTINATION_FILE="$TEST_ROOT/clone-destination"
  export TEST_CHILD_ACTIVITY_FILE="$TEST_ROOT/child-activity"
  export TEST_CLEANUP_PROCESS_STATE_FILE="$TEST_ROOT/cleanup-process-state"
  export PATH="$fake_bin:$PATH"
  export PLUGIN_GIT_COMMAND_TIMEOUT_SECONDS=1

  export TEST_GIT_MODE=clone_timeout
  if output="$(_plugin_git_with_timeout clone clone https://github.com/trusted/clone-timeout.git "$TEST_ROOT/direct-clone" 2>&1)"; then
    return 1
  else
    helper_status=$?
  fi
  [[ "$helper_status" == 124 ]] || return 1
  [[ "$output" == *"Git clone timed out after 1 seconds."* ]] || return 1
  clone_pid="$(cat "$TEST_GIT_PID_FILE")" || return 1
  if kill -0 "$clone_pid" 2>/dev/null; then
    log_error "Timed-out git clone process was not reaped."
    return 1
  fi

  export TEST_GIT_MODE=clone_ignore_term
  export PLUGIN_GIT_SUPERVISOR_KILL_AFTER_SECONDS=0.2s
  rm -f -- "$TEST_GIT_PID_FILE"
  if output="$(_plugin_git_with_timeout clone clone https://github.com/trusted/clone-timeout.git "$TEST_ROOT/ignored-term-clone" 2>&1)"; then
    return 1
  else
    helper_status=$?
  fi
  [[ "$helper_status" == 124 ]] || return 1
  [[ "$output" == *"Git clone timed out after 1 seconds."* ]] || return 1
  clone_pid="$(cat "$TEST_GIT_PID_FILE")" || return 1
  if kill -0 "$clone_pid" 2>/dev/null; then
    log_error "SIGTERM-ignoring git clone process was not killed and reaped."
    return 1
  fi

  ln -s "$fake_bin/git" "$no_timeout_bin/git"
  if output="$(PATH="$no_timeout_bin" _plugin_git_with_timeout clone clone "$TEST_ROOT/no-timeout-clone" 2>&1)"; then
    return 1
  fi
  [[ "$output" == *"Plugin manager requires 'timeout'."* ]] || return 1
  [[ "$output" == *"Install it with: pkg install coreutils"* ]] || return 1

  export TEST_GIT_MODE=clone_timeout
  export PLUGIN_GIT_SUPERVISOR_KILL_AFTER_SECONDS=5
  rm -f -- "$TEST_GIT_PID_FILE" "$TEST_CHECKOUT_FILE"
  if output="$(update_plugin clone-timeout-plugin 2>&1)"; then
    return 1
  fi
  [[ "$output" == *"Git clone timed out after 1 seconds."* ]] || return 1
  [[ "$output" == *"Failed to clone plugin repository 'trusted/clone-timeout'."* ]] || return 1
  [[ ! -e "$TEST_CHECKOUT_FILE" ]] || return 1
  [[ "$(jq -r '.version' "$PLUGINS_DIR/clone-timeout-plugin/karnel-plugin.json")" == "1.0.0" ]] || return 1
  [[ "$(jq -r '.commit' "$PLUGINS_DIR/clone-timeout-plugin/.karnel-install.json")" == "$old_commit" ]] || return 1
  [[ "$(karnel_main timeout-command)" == "stable" ]] || return 1
  if compgen -G "$PLUGINS_DIR/.karnel-plugin.*" >/dev/null; then
    return 1
  fi

  export TEST_GIT_MODE=checkout_timeout
  rm -f -- "$TEST_GIT_PID_FILE" "$TEST_CHECKOUT_FILE"
  if output="$(update_plugin clone-timeout-plugin 2>&1)"; then
    return 1
  fi
  [[ "$output" == *"Git checkout timed out after 1 seconds."* ]] || return 1
  clone_pid="$(cat "$TEST_GIT_PID_FILE")" || return 1
  if kill -0 "$clone_pid" 2>/dev/null; then
    log_error "Timed-out git checkout process was not reaped."
    return 1
  fi
  [[ "$(jq -r '.version' "$PLUGINS_DIR/clone-timeout-plugin/karnel-plugin.json")" == "1.0.0" ]] || return 1
  [[ "$(karnel_main timeout-command)" == "stable" ]] || return 1
  if compgen -G "$PLUGINS_DIR/.karnel-plugin.*" >/dev/null; then
    return 1
  fi

  export TEST_GIT_MODE=clone_failure
  if output="$(update_plugin clone-timeout-plugin 2>&1)"; then
    return 1
  fi
  [[ "$output" == *"Failed to clone plugin repository 'trusted/clone-timeout'."* ]] || return 1
  [[ "$(jq -r '.version' "$PLUGINS_DIR/clone-timeout-plugin/karnel-plugin.json")" == "1.0.0" ]] || return 1
  [[ "$(karnel_main timeout-command)" == "stable" ]] || return 1
  if compgen -G "$PLUGINS_DIR/.karnel-plugin.*" >/dev/null; then
    return 1
  fi

  export TEST_GIT_MODE=clone_parent_term_child_ignores
  rm -f -- "$TEST_GIT_PID_FILE" "$TEST_GIT_CHILD_PID_FILE" "$TEST_CLONE_DESTINATION_FILE" "$TEST_CHILD_ACTIVITY_FILE" "$TEST_CLEANUP_PROCESS_STATE_FILE"
  if output="$(update_plugin clone-timeout-plugin 2>&1)"; then
    return 1
  fi
  [[ "$output" == *"Git clone timed out after 1 seconds."* ]] || return 1
  [[ "$output" == *"Failed to clone plugin repository 'trusted/clone-timeout'."* ]] || return 1
  [[ -s "$TEST_CHILD_ACTIVITY_FILE" ]] || return 1
  clone_pid="$(cat "$TEST_GIT_PID_FILE")" || return 1
  child_pid="$(cat "$TEST_GIT_CHILD_PID_FILE")" || return 1
  clone_destination="$(cat "$TEST_CLONE_DESTINATION_FILE")" || return 1
  [[ "$child_pid" =~ ^[0-9]+$ ]] || return 1
  [[ "$(cat "$TEST_CLEANUP_PROCESS_STATE_FILE")" == "stopped" ]] || {
    kill -TERM -- "-$clone_pid" 2>/dev/null || :
    kill -KILL -- "-$clone_pid" 2>/dev/null || :
    log_error "A Git descendant survived until staging cleanup."
    return 1
  }
  if ! assert_no_live_process_group "$clone_pid"; then
    kill -TERM -- "-$clone_pid" 2>/dev/null || :
    kill -KILL -- "-$clone_pid" 2>/dev/null || :
    log_error "A process from the timed-out Git group survived the update return."
    return 1
  fi
  [[ ! -e "$clone_destination" ]] || return 1
  child_activity_before="$(wc -c <"$TEST_CHILD_ACTIVITY_FILE")" || return 1
  sleep 0.2
  [[ "$(wc -c <"$TEST_CHILD_ACTIVITY_FILE")" == "$child_activity_before" ]] || return 1
  [[ ! -e "$clone_destination" ]] || return 1
  [[ "$(jq -r '.version' "$PLUGINS_DIR/clone-timeout-plugin/karnel-plugin.json")" == "1.0.0" ]] || return 1
  [[ "$(karnel_main timeout-command)" == "stable" ]] || return 1

  export TEST_GIT_MODE=success
  update_plugin clone-timeout-plugin >/dev/null || return 1
  [[ "$(jq -r '.version' "$PLUGINS_DIR/clone-timeout-plugin/karnel-plugin.json")" == "1.1.0" ]] || return 1
  [[ "$(karnel_main timeout-command)" == "updated" ]] || return 1
}

test_git_sigint_stops_group_before_staging_cleanup() {
  local fake_bin="$TEST_ROOT/sigint-bin"
  local real_timeout git_pid

  reset_state
  real_timeout="$(command -v timeout)" || return 1
  if ! command -v python3 >/dev/null 2>&1; then
    log_error "The SIGINT PTY regression requires python3."
    return 1
  fi
  mkdir -p "$fake_bin" || return 1

  TEST_SIGINT_TIMEOUT_PID_FILE="$TEST_ROOT/sigint-timeout.pid"
  TEST_SIGINT_DRIVER_PID_FILE="$TEST_ROOT/sigint-driver.pid"
  TEST_SIGINT_GIT_PID_FILE="$TEST_ROOT/sigint-git.pid"
  TEST_SIGINT_GIT_CHILD_PID_FILE="$TEST_ROOT/sigint-git-child.pid"
  TEST_SIGINT_ACTIVITY_FILE="$TEST_ROOT/sigint-child-activity"
  TEST_SIGINT_STATUS_FILE="$TEST_ROOT/sigint-helper-status"
  TEST_SIGINT_GROUP_STATE_FILE="$TEST_ROOT/sigint-group-state"
  TEST_SIGINT_STAGE_PRESENT_FILE="$TEST_ROOT/sigint-stage-present"
  TEST_SIGINT_ACTIVITY_BEFORE_FILE="$TEST_ROOT/sigint-activity-before"
  TEST_SIGINT_ACTIVITY_AFTER_FILE="$TEST_ROOT/sigint-activity-after"
  TEST_SIGINT_RESULT_FILE="$TEST_ROOT/sigint-result"
  TEST_SIGINT_WORKER_PID_FILE="$TEST_ROOT/sigint-pty-worker.pid"
  TEST_SIGINT_WORKER_STATUS_FILE="$TEST_ROOT/sigint-worker-status"
  TEST_SIGINT_RUNNER_PID_FILE="$TEST_ROOT/sigint-runner.pid"
  TEST_SIGINT_PENDING_PID_WINDOW_FILE="$TEST_ROOT/sigint-pending-pid-window"
  TEST_SIGINT_SIGNAL_SEEN_FILE="$TEST_ROOT/sigint-runner-signal-seen"
  TEST_SIGINT_BASH_ENV_FILE="$TEST_ROOT/sigint-bash-env"
  TEST_SIGINT_DRIVER_SCRIPT="$TEST_ROOT/sigint-driver.sh"
  TEST_SIGINT_STAGING_DIR="$PLUGINS_DIR/.karnel-plugin.sigint-test"
  TEST_SIGINT_STAGING_PATH="$TEST_SIGINT_STAGING_DIR/repository"
  TEST_SIGINT_REAL_TIMEOUT="$real_timeout"
  export TEST_SIGINT_TIMEOUT_PID_FILE TEST_SIGINT_DRIVER_PID_FILE TEST_SIGINT_GIT_PID_FILE
  export TEST_SIGINT_GIT_CHILD_PID_FILE TEST_SIGINT_ACTIVITY_FILE TEST_SIGINT_STATUS_FILE
  export TEST_SIGINT_GROUP_STATE_FILE TEST_SIGINT_STAGE_PRESENT_FILE
  export TEST_SIGINT_ACTIVITY_BEFORE_FILE TEST_SIGINT_ACTIVITY_AFTER_FILE TEST_SIGINT_RESULT_FILE
  export TEST_SIGINT_WORKER_PID_FILE TEST_SIGINT_WORKER_STATUS_FILE TEST_SIGINT_DRIVER_SCRIPT
  export TEST_SIGINT_RUNNER_PID_FILE
  export TEST_SIGINT_PENDING_PID_WINDOW_FILE
  export TEST_SIGINT_SIGNAL_SEEN_FILE TEST_SIGINT_BASH_ENV_FILE
  export TEST_SIGINT_STAGING_DIR
  export TEST_SIGINT_STAGING_PATH TEST_SIGINT_REAL_TIMEOUT
  export BASH_ENV="$TEST_SIGINT_BASH_ENV_FILE"
  export PLUGIN_GIT_COMMAND_TIMEOUT_SECONDS=30
  export PLUGIN_GIT_SUPERVISOR_KILL_AFTER_SECONDS=1
  export PATH="$fake_bin:$PATH"
  export -f assert_no_live_process_group

  cat >"$TEST_SIGINT_BASH_ENV_FILE" <<'EOF'
if [[ "$0" == "_" ]]; then
  sigint_test_debug_trap() {
    case "$BASH_COMMAND" in
      'git_pid=$!'*)
      if [[ ! -e "$TEST_SIGINT_PENDING_PID_WINDOW_FILE" ]]; then
        trap 'printf "%s\n" "${git_pid:-pending}" >"$TEST_SIGINT_SIGNAL_SEEN_FILE"; record_or_cleanup_git_group INT 130' INT
        : >"$TEST_SIGINT_PENDING_PID_WINDOW_FILE"
        kill -STOP "$BASHPID"
        :
      fi
      ;;
    esac
  }
  trap sigint_test_debug_trap DEBUG
fi
EOF
  cat >"$fake_bin/timeout" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$$" >"$TEST_SIGINT_TIMEOUT_PID_FILE"
exec "$TEST_SIGINT_REAL_TIMEOUT" "$@"
EOF
  cat >"$fake_bin/git" <<'EOF'
#!/usr/bin/env bash
clone_destination="${@: -1}"
printf '%s\n' "$$" >"$TEST_SIGINT_GIT_PID_FILE"
(
  trap '' INT
  while :; do
    mkdir -p -- "$clone_destination" || exit 1
    printf '%s\n' 'late child write' >>"$clone_destination/.child-writes"
    printf x >>"$TEST_SIGINT_ACTIVITY_FILE"
    sleep 0.05
  done
) &
child_pid="$!"
printf '%s\n' "$child_pid" >"$TEST_SIGINT_GIT_CHILD_PID_FILE"
trap 'exit 130' INT
wait "$child_pid"
EOF
  cat >"$TEST_SIGINT_DRIVER_SCRIPT" <<'EOF'
#!/usr/bin/env bash
set -e
source "$KARNEL_PATH/utils/bootstrap.sh"
source "$KARNEL_PATH/utils/env.sh"
source "$KARNEL_PATH/utils/colors.sh"
source "$KARNEL_PATH/utils/log.sh"
source "$KARNEL_PATH/tools/plugins/install.sh"
# install.sh supplies the production default; keep this PTY fixture bounded.
PLUGIN_GIT_COMMAND_TIMEOUT_SECONDS=30
old_int_handler_invoked=0
trap 'old_int_handler_invoked=1' INT
expected_int_trap="$(trap -p INT)"
printf '%s\n' "$$" >"$TEST_SIGINT_DRIVER_PID_FILE"
mkdir -p "$TEST_SIGINT_STAGING_DIR"

set +e
_plugin_git_with_timeout clone clone https://example.invalid/sigint.git "$TEST_SIGINT_STAGING_PATH"
helper_status=$?
set -e
printf '%s\n' "$helper_status" >"$TEST_SIGINT_STATUS_FILE"
restored_int_trap="$(trap -p INT)"
trap_restored=1
if [[ "$restored_int_trap" != "$expected_int_trap" || "$old_int_handler_invoked" != 0 ]]; then
  trap_restored=0
  printf 'SIGINT trap restore mismatch: expected=%q actual=%q old-handler=%s\n' \
    "$expected_int_trap" "$restored_int_trap" "$old_int_handler_invoked" >&2
fi
trap - INT

for process_pid in "$(cat "$TEST_SIGINT_RUNNER_PID_FILE")" "$(cat "$TEST_SIGINT_TIMEOUT_PID_FILE")"; do
  if [[ -r "/proc/$process_pid/stat" ]]; then
    IFS= read -r process_stat <"/proc/$process_pid/stat" || process_stat=""
    process_rest="${process_stat##*) }"
    read -r process_state _ <<<"$process_rest"
    if [[ "$process_state" != Z && "$process_state" != X ]]; then
      printf 'Git runner or timeout still live after helper returned: pid=%s state=%s\n' \
        "$process_pid" "$process_state" >&2
      exit 1
    fi
  fi
done

git_pid="$(cat "$TEST_SIGINT_GIT_PID_FILE")"
if assert_no_live_process_group "$git_pid"; then
  [[ -d "$TEST_SIGINT_STAGING_PATH" ]]
  printf '%s\n' no-live-before-stage-cleanup >"$TEST_SIGINT_GROUP_STATE_FILE"
else
  printf '%s\n' live-before-stage-cleanup >"$TEST_SIGINT_GROUP_STATE_FILE"
  kill -TERM -- "-$git_pid" 2>/dev/null || :
  kill -KILL -- "-$git_pid" 2>/dev/null || :
  exit 1
fi

printf '%s\n' present >"$TEST_SIGINT_STAGE_PRESENT_FILE"
activity_before="$(wc -c <"$TEST_SIGINT_ACTIVITY_FILE")"
printf '%s\n' "$activity_before" >"$TEST_SIGINT_ACTIVITY_BEFORE_FILE"
rm -rf -- "$TEST_SIGINT_STAGING_DIR"
sleep 0.2
activity_after="$(wc -c <"$TEST_SIGINT_ACTIVITY_FILE")"
printf '%s\n' "$activity_after" >"$TEST_SIGINT_ACTIVITY_AFTER_FILE"

[[ "$helper_status" == 130 ]]
[[ "$activity_after" == "$activity_before" ]]
[[ ! -e "$TEST_SIGINT_STAGING_DIR" ]]
[[ "$trap_restored" == 1 ]]
printf '%s\n' passed >"$TEST_SIGINT_RESULT_FILE"
EOF
  chmod +x "$fake_bin/timeout" "$fake_bin/git" "$TEST_SIGINT_DRIVER_SCRIPT" || return 1

  python3 - <<'PY'
import errno
import os
import pty
import select
import signal
import sys
import termios
import time

output = bytearray()
controller_pid = -1
master_fd = -1
controller_reaped = False
test_ok = False

def read_pid(variable):
    with open(os.environ[variable], encoding="ascii") as handle:
        value = handle.read().strip()
    if not value:
        raise FileNotFoundError(f"{variable} is not populated yet")
    if not value.isdigit():
        raise RuntimeError(f"invalid PID in {variable}: {value!r}")
    return int(value)

def optional_text(variable):
    try:
        with open(os.environ[variable], encoding="ascii") as handle:
            return handle.read().strip()
    except OSError:
        return "<missing>"

def proc_pgid(pid):
    with open(f"/proc/{pid}/stat", encoding="ascii") as handle:
        stat_line = handle.read()
    fields = stat_line[stat_line.rfind(")") + 2 :].split()
    return int(fields[2])

def proc_state(pid):
    with open(f"/proc/{pid}/stat", encoding="ascii") as handle:
        stat_line = handle.read()
    fields = stat_line[stat_line.rfind(")") + 2 :].split()
    return fields[0]

def sigint_pending(pid):
    mask = 1 << (signal.SIGINT - 1)
    pending = 0
    with open(f"/proc/{pid}/status", encoding="ascii") as handle:
        for line in handle:
            if line.startswith(("SigPnd:", "ShdPnd:")):
                pending |= int(line.split()[1], 16)
    return bool(pending & mask)

def sigint_handler_caught(pid):
    mask = 1 << (signal.SIGINT - 1)
    with open(f"/proc/{pid}/status", encoding="ascii") as handle:
        for line in handle:
            if line.startswith("SigCgt:"):
                return bool(int(line.split()[1], 16) & mask)
    return False

def proc_children(pid):
    with open(f"/proc/{pid}/task/{pid}/children", encoding="ascii") as handle:
        return [int(item) for item in handle.read().split()]

def drain(timeout=0.0):
    if master_fd < 0:
        return
    while select.select([master_fd], [], [], timeout)[0]:
        try:
            output.extend(os.read(master_fd, 4096))
        except OSError:
            return
        timeout = 0.0

def kill_fixture_groups():
    groups = set()
    for variable in (
        "TEST_SIGINT_WORKER_PID_FILE",
        "TEST_SIGINT_DRIVER_PID_FILE",
        "TEST_SIGINT_TIMEOUT_PID_FILE",
        "TEST_SIGINT_GIT_PID_FILE",
    ):
        try:
            groups.add(proc_pgid(read_pid(variable)))
        except (OSError, ValueError, RuntimeError):
            continue
    for pgid in groups:
        if pgid > 1 and pgid != os.getpgrp():
            try:
                os.killpg(pgid, signal.SIGTERM)
            except ProcessLookupError:
                pass
    time.sleep(0.05)
    for pgid in groups:
        if pgid > 1 and pgid != os.getpgrp():
            try:
                os.killpg(pgid, signal.SIGKILL)
            except ProcessLookupError:
                pass

try:
    controller_pid, master_fd = pty.fork()
    if controller_pid == 0:
        try:
            attrs = termios.tcgetattr(0)
            attrs[3] |= termios.ISIG | termios.ICANON
            attrs[6][termios.VINTR] = b"\x03"
            termios.tcsetattr(0, termios.TCSANOW, attrs)
            signal.signal(signal.SIGTTOU, signal.SIG_IGN)
            ready_read, ready_write = os.pipe()
            worker_pid = os.fork()
            if worker_pid == 0:
                os.close(ready_read)
                os.setpgid(0, 0)
                with open(os.environ["TEST_SIGINT_WORKER_PID_FILE"], "w", encoding="ascii") as handle:
                    handle.write(f"{os.getpid()}\n")
                os.write(ready_write, b"R")
                os.close(ready_write)
                driver = os.environ["TEST_SIGINT_DRIVER_SCRIPT"]
                os.execv("/bin/bash", ["bash", "--noprofile", "--norc", driver])
            os.close(ready_write)
            if os.read(ready_read, 1) != b"R":
                raise RuntimeError("PTY worker did not establish its process group")
            os.close(ready_read)
            try:
                os.setpgid(worker_pid, worker_pid)
            except OSError as error:
                if error.errno not in (errno.EACCES, errno.EPERM):
                    raise
            os.tcsetpgrp(0, worker_pid)
            _, worker_status = os.waitpid(worker_pid, 0)
            os.tcsetpgrp(0, os.getpgrp())
            if os.WIFEXITED(worker_status):
                worker_result = f"exit:{os.WEXITSTATUS(worker_status)}"
            else:
                worker_result = f"signal:{os.WTERMSIG(worker_status)}"
            with open(os.environ["TEST_SIGINT_WORKER_STATUS_FILE"], "w", encoding="ascii") as handle:
                handle.write(f"{worker_result}\n")
            if os.WIFEXITED(worker_status):
                os._exit(os.WEXITSTATUS(worker_status))
            os._exit(128 + os.WTERMSIG(worker_status))
        except BaseException as error:
            os.write(2, f"PTY controller failed: {error!r}\n".encode())
            os._exit(2)

    deadline = time.monotonic() + 12
    ready = False
    while time.monotonic() < deadline:
        drain(0.05)
        try:
            driver_pid = read_pid("TEST_SIGINT_DRIVER_PID_FILE")
            worker_pid = read_pid("TEST_SIGINT_WORKER_PID_FILE")
            timeout_pid = read_pid("TEST_SIGINT_TIMEOUT_PID_FILE")
            git_pid = read_pid("TEST_SIGINT_GIT_PID_FILE")
            child_pid = read_pid("TEST_SIGINT_GIT_CHILD_PID_FILE")
            foreground_pgid = os.tcgetpgrp(master_fd)
            controller_pgid = proc_pgid(controller_pid)
            driver_pgid = proc_pgid(driver_pid)
            worker_pgid = proc_pgid(worker_pid)
            timeout_pgid = proc_pgid(timeout_pid)
            git_pgid = proc_pgid(git_pid)
            child_pgid = proc_pgid(child_pid)
            runners = proc_children(timeout_pid)
            runner_pid = runners[0] if runners else -1
            runner_pgid = proc_pgid(runner_pid) if runner_pid > 0 else -1
            runner_state = proc_state(runner_pid) if runner_pid > 0 else ""
            with open(os.environ["TEST_SIGINT_ACTIVITY_FILE"], "rb") as handle:
                activity_started = bool(handle.read(1))
            pending_pid_window = os.path.exists(
                os.environ["TEST_SIGINT_PENDING_PID_WINDOW_FILE"]
            )
            if activity_started and pending_pid_window and runner_state == "T":
                if not sigint_handler_caught(runner_pid):
                    raise RuntimeError("runner SIGINT handler was not installed before its pending-PID stop")
                groups_match = (
                    driver_pgid == foreground_pgid
                    and worker_pgid == foreground_pgid
                    and controller_pgid not in (foreground_pgid, timeout_pgid, git_pgid)
                    and timeout_pgid == timeout_pid
                    and timeout_pgid != foreground_pgid
                    and runner_pgid == timeout_pgid
                    and git_pgid == child_pgid
                    and git_pgid not in (foreground_pgid, timeout_pgid)
                )
                if not groups_match:
                    raise RuntimeError(
                        "PTY process groups are not isolated as expected: "
                        f"foreground={foreground_pgid}, controller={controller_pgid}, "
                        f"driver={driver_pgid}, worker={worker_pgid}, "
                        f"timeout={timeout_pgid}, runner={runner_pgid}, "
                        f"git={git_pgid}, git_child={child_pgid}"
                    )
                with open(os.environ["TEST_SIGINT_RUNNER_PID_FILE"], "w", encoding="ascii") as handle:
                    handle.write(f"{runner_pid}\n")
                ready = True
                break
        except (FileNotFoundError, ProcessLookupError, ValueError, OSError):
            pass
        time.sleep(0.03)
    if not ready:
        raise RuntimeError("PTY fixture did not reach a verified foreground/Git-group state")

    # VINTR reaches the foreground driver; the runner is stopped before git_pid assignment.
    runner_pid = read_pid("TEST_SIGINT_RUNNER_PID_FILE")
    if proc_state(runner_pid) != "T":
        raise RuntimeError("runner left the deterministic pending-PID stop before VINTR")
    if sigint_pending(runner_pid):
        raise RuntimeError("runner already had SIGINT pending before PTY VINTR")
    os.write(master_fd, b"\x03")
    pending_deadline = time.monotonic() + 5
    while time.monotonic() < pending_deadline and not sigint_pending(runner_pid):
        drain(0.05)
    if not sigint_pending(runner_pid):
        raise RuntimeError("PTY VINTR was not relayed as SIGINT to the stopped runner")
    if proc_state(runner_pid) != "T":
        raise RuntimeError("runner resumed before the harness observed SIGINT pending")
    os.kill(runner_pid, signal.SIGCONT)
    signal_seen_path = os.environ["TEST_SIGINT_SIGNAL_SEEN_FILE"]
    signal_deadline = time.monotonic() + 5
    while time.monotonic() < signal_deadline and not os.path.exists(signal_seen_path):
        drain(0.05)
    if not os.path.exists(signal_seen_path):
        raise RuntimeError("resumed runner did not record SIGINT before Git PID assignment")
    with open(signal_seen_path, encoding="ascii") as handle:
        signal_git_pid = handle.read().strip()
    if signal_git_pid != "pending":
        raise RuntimeError(f"runner handled SIGINT after Git PID assignment: pid={signal_git_pid}")
    result_path = os.environ["TEST_SIGINT_RESULT_FILE"]
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline and not os.path.exists(result_path):
        drain(0.05)
        done, controller_status = os.waitpid(controller_pid, os.WNOHANG)
        if done:
            controller_reaped = True
            if not os.WIFEXITED(controller_status) or os.WEXITSTATUS(controller_status) != 0:
                if os.WIFEXITED(controller_status):
                    controller_result = f"exit:{os.WEXITSTATUS(controller_status)}"
                else:
                    controller_result = f"signal:{os.WTERMSIG(controller_status)}"
                raise RuntimeError(
                    "PTY worker exited before cleanup assertions "
                    f"(controller={controller_result}, "
                    f"worker={optional_text('TEST_SIGINT_WORKER_STATUS_FILE')}, "
                    f"helper={optional_text('TEST_SIGINT_STATUS_FILE')}, "
                    f"group={optional_text('TEST_SIGINT_GROUP_STATE_FILE')})"
                )
            break
    if not os.path.exists(result_path):
        raise RuntimeError("Ctrl-C did not complete Git cleanup and staging assertions")

    with open(os.environ["TEST_SIGINT_STATUS_FILE"], encoding="ascii") as handle:
        helper_status = handle.read().strip()
    with open(os.environ["TEST_SIGINT_GROUP_STATE_FILE"], encoding="ascii") as handle:
        group_state = handle.read().strip()
    with open(os.environ["TEST_SIGINT_STAGE_PRESENT_FILE"], encoding="ascii") as handle:
        stage_state = handle.read().strip()
    with open(os.environ["TEST_SIGINT_ACTIVITY_BEFORE_FILE"], encoding="ascii") as handle:
        activity_before = handle.read().strip()
    with open(os.environ["TEST_SIGINT_ACTIVITY_AFTER_FILE"], encoding="ascii") as handle:
        activity_after = handle.read().strip()
    if helper_status != "130":
        raise RuntimeError(f"SIGINT helper status was {helper_status}, expected 130")
    if group_state != "no-live-before-stage-cleanup" or stage_state != "present":
        raise RuntimeError("Git group was not confirmed empty before staging cleanup")
    if activity_before != activity_after:
        raise RuntimeError("Git descendant wrote to staging after the cleanup boundary")
    if os.path.exists(os.environ["TEST_SIGINT_STAGING_DIR"]):
        raise RuntimeError("staging directory remained after the cleanup assertion")

    if not controller_reaped:
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            drain(0.05)
            done, controller_status = os.waitpid(controller_pid, os.WNOHANG)
            if done:
                controller_reaped = True
                break
        if (
            not controller_reaped
            or not os.WIFEXITED(controller_status)
            or os.WEXITSTATUS(controller_status) != 0
        ):
            raise RuntimeError("PTY controller did not exit cleanly")
    test_ok = True
except BaseException as error:
    drain(0.0)
    print(f"SIGINT PTY regression failed: {error}", file=sys.stderr)
    if output:
        print(output.decode(errors="replace"), file=sys.stderr)
finally:
    if not test_ok:
        kill_fixture_groups()
        if controller_pid > 0 and not controller_reaped:
            try:
                os.kill(controller_pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                os.waitpid(controller_pid, 0)
            except ChildProcessError:
                pass
    if master_fd >= 0:
        os.close(master_fd)

if not test_ok:
    raise SystemExit(1)
PY

  git_pid="$(cat "$TEST_SIGINT_GIT_PID_FILE")" || return 1
  [[ "$(cat "$TEST_SIGINT_STATUS_FILE")" == 130 ]] || return 1
  [[ "$(cat "$TEST_SIGINT_GROUP_STATE_FILE")" == "no-live-before-stage-cleanup" ]] || return 1
  [[ "$(cat "$TEST_SIGINT_STAGE_PRESENT_FILE")" == present ]] || return 1
  [[ "$(cat "$TEST_SIGINT_ACTIVITY_BEFORE_FILE")" == "$(cat "$TEST_SIGINT_ACTIVITY_AFTER_FILE")" ]] || return 1
  [[ ! -e "$TEST_SIGINT_STAGING_DIR" ]] || return 1
  assert_no_live_process_group "$git_pid" || return 1
}

test_registry_root_is_pinned_and_verified() {
  local original_checksum="$PLUGIN_REGISTRY_SHA256"
  local checksum

  [[ "$PLUGIN_REGISTRY_COMMIT" == "40b33a21ac10e1c6e9f8b531f889b3c9c360b94b" ]] || return 1
  [[ "$PLUGIN_REGISTRY_SHA256" == "8dd627ab5b035eedeeb473946246b0a7360a812f1f2eb29fee673d3527243caf" ]] || return 1
  [[ "$PLUGIN_REGISTRY_URL" == *"/$PLUGIN_REGISTRY_COMMIT/registry.json" ]] || return 1
  [[ "$PLUGIN_REGISTRY_COMMIT" =~ ^[0-9a-f]{40}$ ]] || return 1
  [[ "$PLUGIN_REGISTRY_SHA256" =~ ^[0-9a-f]{64}$ ]] || return 1

  checksum="$(_plugin_file_sha256 "$TEST_REGISTRY")" || return 1
  PLUGIN_REGISTRY_SHA256="$checksum"
  _plugin_verify_registry_checksum "$TEST_REGISTRY" || return 1

  PLUGIN_REGISTRY_SHA256="0000000000000000000000000000000000000000000000000000000000000000"
  if _plugin_verify_registry_checksum "$TEST_REGISTRY" >/dev/null 2>&1; then
    PLUGIN_REGISTRY_SHA256="$original_checksum"
    return 1
  fi
  PLUGIN_REGISTRY_SHA256="$original_checksum"
}

run_test "registry multiline, filters and empty registry" test_registry_multiline_search_and_empty_registry
run_test "valid approved installation and dispatch" test_valid_install_and_dispatch
run_test "official-style subdirectory plugin completes the trusted flow" test_official_style_plugin_from_subdirectory
run_test "missing or malformed manifest rolls back" test_missing_and_malformed_manifests_leave_no_residue
run_test "schema, integrity, compatibility, handlers, symlinks and native collisions are rejected" test_schema_integrity_compatibility_handlers_symlinks_and_native_collisions_are_rejected
run_test "interrupted replacement and legacy reinstall recover safely" test_interrupted_replacement_and_legacy_reinstall_are_recovered
run_test "active operation lock prevents concurrent activation" test_active_operation_lock_prevents_concurrent_activation
run_test "active operation lock prevents concurrent removal" test_active_operation_lock_prevents_removal
run_test "stale operation locks are recovered" test_stale_operation_locks_are_recovered
run_test "create works and legacy module does not clone Karnel" test_create_and_legacy_module_do_not_install_false_plugin
run_test "path traversal is rejected" test_path_traversal_is_rejected
run_test "plugin command collisions are blocked" test_command_collisions_are_blocked
run_test "dispatcher preserves command exit code" test_dispatch_preserves_plugin_exit_code
run_test "plugin update and reinstall preserve disabled state and config" test_update_and_reinstall_preserve_plugin_user_state
run_test "plugin state mutations respect active operation lock" test_plugin_state_mutations_respect_active_operation_lock
run_test "approved update is atomic and records commit" test_update_is_atomic_and_records_new_commit
run_test "reinstall uses validated replacement" test_reinstall_uses_validated_replacement
run_test "removal stays inside plugin directory" test_secure_removal_and_symlink_guard
run_test "failed update preserves installed plugin" test_failed_update_rolls_back
run_test "network failures and unsafe trust gate" test_network_failure_and_unsafe_trust_gate
run_test "git clone timeout kills descendants before staging cleanup" test_clone_timeout_and_failure_clean_staging
run_test "SIGINT before timeout kills descendants before staging cleanup" test_git_sigint_stops_group_before_staging_cleanup
run_test "registry root is pinned and checksum verified" test_registry_root_is_pinned_and_verified

printf 'Plugin tests: %d run, %d failure(s)\n' "$TESTS_RUN" "$TESTS_FAILED"
((TESTS_FAILED == 0))
