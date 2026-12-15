#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

mkdir -p "$TEST_ROOT/cli-home"
cli_json=$(HOME="$TEST_ROOT/cli-home" \
  XDG_CONFIG_HOME="$TEST_ROOT/cli-home/config" \
  XDG_CACHE_HOME="$TEST_ROOT/cli-home/cache" \
  XDG_DATA_HOME="$TEST_ROOT/cli-home/data" \
  bash "$ROOT_DIR/karnel/bin/karnel" stats --json)
printf '%s\n' "$cli_json" | node -e '
const report = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
if (!report.version || !report.paths || !report.runtime || !Array.isArray(report.modules)) {
  throw new Error("stats JSON is missing required fields");
}
if (report.totals.modules !== 17 || report.modules.length !== 17) {
  throw new Error("stats JSON module inventory is incomplete");
}
if (!Number.isInteger(report.tools.total) || !report.tools.by_module.ai) {
  throw new Error("stats JSON tool counts are missing");
}
if (typeof report.disk_usage.framework !== "string") {
  throw new Error("stats JSON disk usage is not represented as strings");
}
'

# Exercise JSON escaping and inventory counts with an isolated fixture whose
# paths include quotes and control characters.
export KARNEL_PATH="$TEST_ROOT/framework \"quoted\""
export KARNEL_PATH+=$'\nnext'
export KARNEL_DATA="$TEST_ROOT/data \\ quoted"
export KARNEL_CACHE="$TEST_ROOT/cache"
export KARNEL_CACHE+=$'\tnext'
export KARNEL_CONFIG="$TEST_ROOT/config"
export KARNEL_PLUGINS="$KARNEL_DATA/plugins"
export KARNEL_VERSION=9.8.7
export SHELL=/bin/zsh
export EXPECTED_FRAMEWORK="$KARNEL_PATH"
export EXPECTED_DATA="$KARNEL_DATA"
mkdir -p \
  "$KARNEL_PATH/tools/ai/sample" \
  "$KARNEL_PATH/tools/utils/first" \
  "$KARNEL_PATH/tools/utils/second" \
  "$KARNEL_DATA/ai" \
  "$KARNEL_DATA/ownership/ai" \
  "$KARNEL_PLUGINS/sample" \
  "$KARNEL_CACHE" \
  "$KARNEL_CONFIG"
: >"$KARNEL_DATA/ai/.installed"
: >"$KARNEL_DATA/ownership/ai/tool-a"
: >"$KARNEL_DATA/ownership/ai/tool-b"

import() { :; }
log_error() { printf '%s\n' "$*" >&2; }
# shellcheck source=../karnel/cli/commands/stats.sh
source "$ROOT_DIR/karnel/cli/commands/stats.sh"
fixture_json=$(stats_main --json)
printf '%s\n' "$fixture_json" | node -e '
const report = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
const ai = report.modules.find((module) => module.name === "ai");
const plugin = report.modules.find((module) => module.name === "plugin");
if (report.paths.framework !== process.env.EXPECTED_FRAMEWORK) {
  throw new Error("framework path was not JSON-escaped and restored correctly");
}
if (report.paths.data !== process.env.EXPECTED_DATA) {
  throw new Error("data path was not preserved");
}
if (!ai || !ai.installed || ai.managed_tools !== 2 || !plugin?.installed) {
  throw new Error("module installation or ownership status is incorrect");
}
if (report.tools.by_module.ai !== 1 || report.tools.by_module.utils !== 2 ||
    report.tools.total !== 3 || report.tools.modules_with_tools !== 2) {
  throw new Error("available tool counts are incorrect");
}
if (report.totals.installed_modules !== 2 || report.runtime.shell !== "zsh") {
  throw new Error("summary totals or runtime fields are incorrect");
}
'

default_text=$(HOME="$TEST_ROOT/cli-home" \
  XDG_CONFIG_HOME="$TEST_ROOT/cli-home/config" \
  XDG_CACHE_HOME="$TEST_ROOT/cli-home/cache" \
  XDG_DATA_HOME="$TEST_ROOT/cli-home/data" \
  bash "$ROOT_DIR/karnel/bin/karnel" stats)
[[ "$default_text" == *"KARNEL STATS"* ]] || fail "default stats output changed"

D_CYAN=
NC=
log_info() { printf '%s\n' "$*"; }
du() {
  if [[ "${1:-}" == "-sch" ]]; then
    printf '20K framework\n8K data\n4K cache\n32K total\n'
  elif [[ "$#" -gt 2 ]]; then
    printf '20K framework\n8K data\n4K cache\n'
  else
    printf '1K %s\n' "${2:-}"
  fi
}
disk_text=$(_stats_disk)
[[ "$disk_text" == *"Total:"*"32K"* ]] || fail "text stats total did not sum framework, data, and cache"
unset -f du log_info

usage_status=0
stats_main --unknown >/dev/null 2>&1 || usage_status=$?
[[ "$usage_status" == 2 ]] || fail "unknown stats option did not return status 2"

printf 'Karnel stats JSON: CLI schema, path escaping, module/tool counts, and default output verified\n'
