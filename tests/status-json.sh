#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}
mkdir -p "$TEST_ROOT/home"
json_output=$(HOME="$TEST_ROOT/home" \
  XDG_CONFIG_HOME="$TEST_ROOT/home/config" \
  XDG_CACHE_HOME="$TEST_ROOT/home/cache" \
  XDG_DATA_HOME="$TEST_ROOT/home/data" \
  XDG_STATE_HOME="$TEST_ROOT/home/state" \
  XDG_RUNTIME_DIR="$TEST_ROOT/home/runtime" \
  bash "$ROOT_DIR/karnel/bin/karnel" status --json)
printf '%s\n' "$json_output" | node -e '
const report = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
const isNullableInteger = (value) => value === null || Number.isInteger(value);
if (typeof report.version !== "string" || !report.version) {
  throw new Error("status JSON is missing its version");
}
if (report.disk_free !== null && typeof report.disk_free !== "string") {
  throw new Error("disk_free must be a string or null");
}
if (!report.memory || !isNullableInteger(report.memory.total_mb) ||
    !isNullableInteger(report.memory.available_mb) ||
    ![null, true, false].includes(report.memory.low)) {
  throw new Error("memory fields have invalid types");
}
if (!report.uptime || !isNullableInteger(report.uptime.seconds) ||
    !isNullableInteger(report.uptime.days) ||
    !isNullableInteger(report.uptime.hours) ||
    !isNullableInteger(report.uptime.minutes)) {
  throw new Error("uptime fields have invalid types");
}
for (const name of ["postgresql", "code_server", "omni_route", "robin"]) {
  const service = report.services?.[name];
  if (!service || typeof service.running !== "boolean") {
    throw new Error(`${name} service status is missing`);
  }
  if ("installed" in service && typeof service.installed !== "boolean") {
    throw new Error(`${name} installed flag is not boolean`);
  }
}
if (!["reachable", "unreachable", "unknown"].includes(report.internet)) {
  throw new Error("internet state is invalid");
}
if (!isNullableInteger(report.last_update_check_days_ago) ||
    !Array.isArray(report.running_services) ||
    !report.running_services.every((name) => typeof name === "string")) {
  throw new Error("status summary fields have invalid types");
}
'
text_output=$(HOME="$TEST_ROOT/home" \
  XDG_CONFIG_HOME="$TEST_ROOT/home/config" \
  XDG_CACHE_HOME="$TEST_ROOT/home/cache" \
  XDG_DATA_HOME="$TEST_ROOT/home/data" \
  XDG_STATE_HOME="$TEST_ROOT/home/state" \
  XDG_RUNTIME_DIR="$TEST_ROOT/home/runtime" \
  bash "$ROOT_DIR/karnel/bin/karnel" status)
[[ "$text_output" == *"Karnel Status"* ]] || fail "default status output changed"
[[ "$text_output" != *'"disk_free"'* ]] || fail "default status output unexpectedly became JSON"
usage_status=0
HOME="$TEST_ROOT/home" \
  XDG_CONFIG_HOME="$TEST_ROOT/home/config" \
  XDG_CACHE_HOME="$TEST_ROOT/home/cache" \
  XDG_DATA_HOME="$TEST_ROOT/home/data" \
  XDG_STATE_HOME="$TEST_ROOT/home/state" \
  XDG_RUNTIME_DIR="$TEST_ROOT/home/runtime" \
  bash "$ROOT_DIR/karnel/bin/karnel" status --unknown >/dev/null 2>"$TEST_ROOT/usage-error" || usage_status=$?
[[ "$usage_status" == 2 ]] || fail "unknown status option did not return status 2"
grep -q 'Usage: karnel status \[--json\]' "$TEST_ROOT/usage-error" || fail "unknown status option did not print usage"
printf 'Karnel status JSON: schema, text output compatibility, and option validation verified\n'
