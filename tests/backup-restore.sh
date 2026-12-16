#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d)
MAIN_BASHPID=$BASHPID
trap '[[ $BASHPID != $MAIN_BASHPID ]] || rm -rf "$TEST_ROOT"' EXIT
PASSED=0

setup_commands() {
  import() { :; }
  box() { :; }
  separator_section() { :; }
  log_info() { :; }
  log_warn() { :; }
  log_error() { :; }
  log_success() { :; }
  termux-reload-settings() { :; }
  loading() { shift; "$@"; }
  dpkg() {
    if [[ ${1:-} == "--get-selections" ]]; then
      printf 'bash\tinstall\n'
    else
      command cat >/dev/null
    fi
  }
  apt-get() { :; }
  read_confirm() { printf -v "$2" y; }
}

setup_environment() {
  local root="$1"
  export HOME="$root/home"
  export PREFIX="$root/prefix"
  export KARNEL_PATH="$root/karnel"
  export KARNEL_DATA="$root/data"
  export KARNEL_CACHE="$root/cache"
  export ROBIN_CONFIG_DIR="$HOME/.config/karnel/robin"
  mkdir -p "$HOME/.ssh" "$HOME/.config/app" "$PREFIX/etc/apt" "$KARNEL_DATA" "$KARNEL_CACHE" \
    "$KARNEL_PATH/tools/demo/tool" "$KARNEL_PATH/bin"
  printf '#!/usr/bin/env bash\n' >"$KARNEL_PATH/tools/demo/tool/install.sh"
  printf '#!/usr/bin/env bash\n' >"$KARNEL_PATH/bin/karnel"
}

load_commands() {
  source "$ROOT_DIR/karnel/utils/backup.sh"
  source "$ROOT_DIR/karnel/cli/commands/backup.sh"
  source "$ROOT_DIR/karnel/cli/commands/restore.sh"
}

new_archive() {
  backup_run false >/dev/null
  _backup_latest "$BACKUP_DIR" 'termux-*.tar.gz'
}

assert_checksum_and_archive_validation() (
  local root="$TEST_ROOT/validation"
  mkdir -p "$root/safe/metadata"
  source "$ROOT_DIR/karnel/utils/backup.sh"
  printf 'pkg install\n' >"$root/safe/metadata/packages.list"
  tar -czf "$root/safe.tar.gz" -C "$root/safe" .
  sha256sum "$root/safe.tar.gz" >"$root/safe.tar.gz.sha256"
  _backup_verify_checksum "$root/safe.tar.gz"
  _backup_archive_safe "$root/safe.tar.gz"
  printf 'bad\n' >"$root/safe.tar.gz.sha256"
  if _backup_verify_checksum "$root/safe.tar.gz"; then return 1; fi
)

assert_backup_and_snapshot_filter_secrets() (
  local root="$TEST_ROOT/filter"
  setup_commands
  setup_environment "$root"
  export OPENAI_API_KEY=must-not-be-backed-up
  printf 'shell\n' >"$HOME/.bashrc"
  printf 'private-key-must-not-be-backed-up\n' >"$HOME/.ssh/id_test"
  printf 'ssh-ed25519 public\n' >"$HOME/.ssh/id_test.pub"
  printf 'env-secret-must-not-be-backed-up\n' >"$HOME/.config/app/.env.local"
  printf 'credential-must-not-be-backed-up\n' >"$HOME/.config/app/credentials.json"
  printf 'safe\n' >"$HOME/.config/app/settings"
  load_commands

  backup_run false >/dev/null
  backup_snapshot safe-name >/dev/null
  local archive contents listing count=0
  for archive in "$BACKUP_DIR"/*.tar.gz; do
    contents=$(tar -xOzf "$archive" 2>/dev/null)
    listing=$(tar -tzf "$archive")
    [[ "$contents" != *must-not-be-backed-up* ]]
    [[ "$listing" == *'./metadata/packages.list'* ]]
    [[ "$listing" == *'./metadata/tool-catalog.list'* ]]
    [[ "$listing" == *'./config/ssh/id_test.pub'* ]]
    [[ "$listing" == *'./config/config/app/settings'* ]]
    _backup_verify_checksum "$archive"
    ((count += 1))
  done
  [[ $count -eq 2 ]]
)

assert_invalid_snapshot_name_and_collection_failure() (
  local root="$TEST_ROOT/failure"
  setup_commands
  setup_environment "$root"
  printf 'shell\n' >"$HOME/.bashrc"
  load_commands
  if backup_snapshot '../escape' >/dev/null; then return 1; fi
  [[ ! -e "$KARNEL_DATA/escape.tar.gz" ]]

  cp() { return 1; }
  if backup_run false >/dev/null; then return 1; fi
  ! compgen -G "$BACKUP_DIR/*.tar.gz" >/dev/null
)

assert_backup_rejects_symlink_source_ancestors() (
  local root="$TEST_ROOT/source-symlink" outside="$TEST_ROOT/source-symlink-outside"
  setup_commands
  setup_environment "$root"
  mkdir -p "$outside/app"
  printf 'must-not-be-read\n' >"$outside/app/settings"
  rmdir "$HOME/.config/app" "$HOME/.config"
  ln -s "$outside" "$HOME/.config"
  load_commands

  if backup_run false >/dev/null; then return 1; fi
  ! compgen -G "$BACKUP_DIR/*.tar.gz" >/dev/null
)

assert_backup_temp_files_are_unique() (
  local root="$TEST_ROOT/temp-files" first second first_pid second_pid
  setup_commands
  setup_environment "$root"
  load_commands

  _backup_temp_file "$BACKUP_DIR" backup-stage >"$root/first" & first_pid=$!
  _backup_temp_file "$BACKUP_DIR" backup-stage >"$root/second" & second_pid=$!
  wait "$first_pid"
  wait "$second_pid"
  first=$(<"$root/first")
  second=$(<"$root/second")
  [[ "$first" != "$second" && -f "$first" && -f "$second" ]]
  rm -f -- "$first" "$second"
)

assert_concurrent_backups_get_distinct_names() (
  local root="$TEST_ROOT/concurrent"
  setup_commands
  setup_environment "$root"
  load_commands
  date() {
    if [[ ${1:-} == '+%Y%m%d_%H%M%S' ]]; then
      printf '20260101_010101\n'
    else
      command date "$@"
    fi
  }
  printf 'existing-backup\n' >"$BACKUP_DIR/termux-20260101_010101.tar.gz"
  printf 'existing-checksum\n' >"$BACKUP_DIR/termux-20260101_010101.tar.gz.sha256"
  backup_run false >/dev/null & local first=$!
  backup_run false >/dev/null & local second=$!
  wait "$first"
  wait "$second"
  local archives=("$BACKUP_DIR"/termux-20260101_010101*.tar.gz)
  [[ ${#archives[@]} -eq 3 ]]
  grep -qFx existing-backup "$BACKUP_DIR/termux-20260101_010101.tar.gz"
  local archive verified=0
  for archive in "${archives[@]}"; do
    [[ "$archive" == "$BACKUP_DIR/termux-20260101_010101.tar.gz" ]] && continue
    _backup_verify_checksum "$archive"
    ((verified += 1))
  done
  [[ $verified -eq 2 ]]
)

assert_backup_list_json() (
  local root="$TEST_ROOT/list-json" empty_json output weird_name checksum termux_size
  local D_CYAN="" D_GREEN="" NC=""
  setup_commands
  setup_environment "$root"
  load_commands

  empty_json=$(backup_list --json)
  printf '%s\n' "$empty_json" | node -e '
const report = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
if (!Array.isArray(report.backups) || report.backups.length !== 0 || report.total !== 0) {
  throw new Error("empty backup list JSON has an invalid schema");
}
'

  printf 'archive payload' >"$BACKUP_DIR/termux-fixture.tar.gz"
  printf 'snapshot payload' >"$BACKUP_DIR/snapshot-no-checksum.tar.gz"
  weird_name=$'snapshot-quoted"\\\nname.tar.gz'
  printf 'unusual filename payload' >"$BACKUP_DIR/$weird_name"
  sha256sum "$BACKUP_DIR/termux-fixture.tar.gz" >"$BACKUP_DIR/termux-fixture.tar.gz.sha256"
  checksum=$(awk 'NR == 1 {print $1}' "$BACKUP_DIR/termux-fixture.tar.gz.sha256")
  termux_size=$(wc -c <"$BACKUP_DIR/termux-fixture.tar.gz")
  output=$(backup_list --json)
  printf '%s\n' "$output" | EXPECTED_CHECKSUM="$checksum" TERMUX_SIZE="$termux_size" \
    WEIRD_NAME="$weird_name" node -e '
const report = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
if (!Array.isArray(report.backups) || report.total !== 3 || report.backups.length !== 3) {
  throw new Error("backup list JSON has an invalid total");
}
const backups = new Map(report.backups.map((backup) => [backup.file, backup]));
const archive = backups.get("termux-fixture.tar.gz");
if (!archive || archive.size_bytes !== Number(process.env.TERMUX_SIZE) ||
    archive.checksum !== process.env.EXPECTED_CHECKSUM) {
  throw new Error("backup list omitted the archive size or full checksum");
}
const snapshot = backups.get("snapshot-no-checksum.tar.gz");
if (!snapshot || snapshot.checksum !== null) {
  throw new Error("backup without a checksum must expose null");
}
const unusual = backups.get(process.env.WEIRD_NAME);
if (!unusual || !Number.isInteger(unusual.size_bytes)) {
  throw new Error("backup filename was not escaped and decoded correctly");
}
if (report.backups.some((backup) => typeof backup.file !== "string" ||
    !Number.isInteger(backup.size_bytes) || backup.size_bytes < 0 ||
    !(backup.checksum === null || typeof backup.checksum === "string"))) {
  throw new Error("backup list item fields have invalid types");
}
'

  [[ "$(backup_main list --json)" == "$output" ]]
  local text_output
  text_output=$(backup_list)
  [[ "$text_output" == *"FILE"* && "$text_output" == *"termux-fixture.tar.gz"* ]]
  local usage_status=0
  backup_list --unknown >/dev/null 2>&1 || usage_status=$?
  [[ "$usage_status" == 2 ]]
)

assert_backup_list_json_read_failure_has_no_partial_output() (
  local root="$TEST_ROOT/list-json-read-failure" output="" status=0
  setup_commands
  setup_environment "$root"
  load_commands

  printf 'unreadable archive\n' >"$BACKUP_DIR/termux-unreadable.tar.gz"
  chmod 000 "$BACKUP_DIR/termux-unreadable.tar.gz"
  local BACKUP_LIST_TEST_FAIL_WC=1
  wc() {
    if [[ "${BACKUP_LIST_TEST_FAIL_WC:-0}" == "1" && "${1:-}" == "-c" ]]; then
      return 1
    fi
    command wc "$@"
  }

  output=$(backup_list --json 2>"$root/backup-list-error") || status=$?
  [[ "$status" == 1 ]]
  [[ -z "$output" ]]
)

assert_restore_merges_and_restores_dotfiles() (
  local root="$TEST_ROOT/restore"
  setup_commands
  setup_environment "$root"
  printf 'from-backup\n' >"$HOME/.bashrc"
  printf 'archived-setting\n' >"$HOME/.config/app/settings"
  load_commands
  local archive
  archive=$(new_archive)
  printf 'current\n' >"$HOME/.bashrc"
  printf 'external-data\n' >"$HOME/.config/app/external"

  restore_main "$archive" >/dev/null
  grep -qFx from-backup "$HOME/.bashrc"
  grep -qFx archived-setting "$HOME/.config/app/settings"
  grep -qFx external-data "$HOME/.config/app/external"
  ! compgen -G "$HOME/.karnel-restore.*" >/dev/null
)

assert_restore_copy_failure_changes_nothing() (
  local root="$TEST_ROOT/copy-rollback"
  setup_commands
  setup_environment "$root"
  printf 'from-backup\n' >"$HOME/.bashrc"
  printf 'archived\n' >"$HOME/.config/app/settings"
  load_commands
  local archive
  archive=$(new_archive)
  printf 'current\n' >"$HOME/.bashrc"
  printf 'external\n' >"$HOME/.config/app/external"
  cp() {
    local argument
    for argument in "$@"; do
      [[ "$argument" == */config/config/app/. ]] && return 1
    done
    command cp "$@"
  }

  if restore_main "$archive" >/dev/null; then return 1; fi
  grep -qFx current "$HOME/.bashrc"
  grep -qFx external "$HOME/.config/app/external"
)

assert_restore_move_failure_rolls_back() (
  local root="$TEST_ROOT/move-rollback"
  setup_commands
  setup_environment "$root"
  printf 'from-backup\n' >"$HOME/.bashrc"
  printf 'archived\n' >"$HOME/.config/app/settings"
  load_commands
  local archive
  archive=$(new_archive)
  printf 'current\n' >"$HOME/.bashrc"
  printf 'external\n' >"$HOME/.config/app/settings"
  mv() {
    local argument destination=${!#}
    if [[ "$destination" == "$HOME/.config/app" ]]; then
      for argument in "$@"; do
        [[ "$argument" == */staged/* ]] && return 1
      done
    fi
    command mv "$@"
  }

  if restore_main "$archive" >/dev/null; then return 1; fi
  grep -qFx current "$HOME/.bashrc"
  grep -qFx external "$HOME/.config/app/settings"
)

assert_restore_rejects_symlink_destination_ancestors() (
  local root="$TEST_ROOT/destination-symlink" outside="$TEST_ROOT/destination-outside"
  setup_commands
  setup_environment "$root"
  printf 'archived\n' >"$HOME/.config/app/settings"
  load_commands
  local archive
  archive=$(new_archive)
  rm -rf "$HOME/.config"
  mkdir -p "$outside/app"
  printf 'outside\n' >"$outside/app/settings"
  ln -s "$outside" "$HOME/.config"

  if restore_main "$archive" >/dev/null; then return 1; fi
  grep -qFx outside "$outside/app/settings"
)

assert_restore_revalidates_destination_before_commit() (
  local root="$TEST_ROOT/revalidate" outside="$TEST_ROOT/revalidate-outside"
  setup_commands
  setup_environment "$root"
  source "$ROOT_DIR/karnel/utils/backup.sh"
  local source="$root/source" transaction="$root/transaction"
  mkdir -p "$source" "$transaction" "$outside"
  printf 'archived\n' >"$source/settings"
  _backup_restore_reset
  _backup_restore_prepare "$source" "$HOME/.config/app" "$transaction"
  rm -rf "$HOME/.config"
  ln -s "$outside" "$HOME/.config"

  if _backup_restore_commit; then return 1; fi
  [[ ! -e "$outside/app" ]]
)

assert_package_failure_keeps_committed_configuration() (
  local root="$TEST_ROOT/package-failure"
  setup_commands
  setup_environment "$root"
  printf 'archived\n' >"$HOME/.bashrc"
  load_commands
  local archive
  archive=$(new_archive)
  printf 'current\n' >"$HOME/.bashrc"
  apt-get() { return 1; }

  if restore_main "$archive" >/dev/null; then return 1; fi
  grep -qFx archived "$HOME/.bashrc"
  ! compgen -G "$HOME/.karnel-restore.*" >/dev/null
)

assert_cron_uses_executable_and_replaces_bad_entry() (
  local root="$TEST_ROOT/cron" cron_file="$TEST_ROOT/cron/installed"
  setup_commands
  setup_environment "$root"
  load_commands
  # shellcheck disable=SC2030 # intentionally scoped to this test subshell
  local KARNEL_BIN="$ROOT_DIR/karnel/bin"
  crontab() {
    if [[ ${1:-} == -l ]]; then
      printf '0 3 * * * %s backup\n' "$KARNEL_BIN"
    else
      command cat >"$cron_file"
    fi
  }
  backup_cron >/dev/null
  grep -qF "$ROOT_DIR/karnel/bin/karnel backup" "$cron_file"
  if grep -qF "$ROOT_DIR/karnel/bin backup" "$cron_file"; then return 1; fi
)

assert_backup_restore_delegates() (
  local root="$TEST_ROOT/delegation" called=""
  setup_commands
  setup_environment "$root"
  source "$ROOT_DIR/karnel/utils/backup.sh"
  source "$ROOT_DIR/karnel/cli/commands/backup.sh"
  restore_main() { called="$*"; }
  backup_main restore one.tar.gz
  [[ "$called" == one.tar.gz ]]
)

tests=(
  assert_checksum_and_archive_validation
  assert_backup_and_snapshot_filter_secrets
  assert_invalid_snapshot_name_and_collection_failure
  assert_backup_rejects_symlink_source_ancestors
  assert_backup_temp_files_are_unique
  assert_concurrent_backups_get_distinct_names
  assert_backup_list_json
  assert_backup_list_json_read_failure_has_no_partial_output
  assert_restore_merges_and_restores_dotfiles
  assert_restore_copy_failure_changes_nothing
  assert_restore_move_failure_rolls_back
  assert_restore_rejects_symlink_destination_ancestors
  assert_restore_revalidates_destination_before_commit
  assert_package_failure_keeps_committed_configuration
  assert_cron_uses_executable_and_replaces_bad_entry
  assert_backup_restore_delegates
)

for test_name in "${tests[@]}"; do
  printf '  %s\n' "$test_name"
  "$test_name"
  ((PASSED += 1))
done
printf 'Backup/restore regression contracts: %d passed\n' "$PASSED"
