#!/usr/bin/env bash

import "@/utils/log"
import "@/utils/colors"

status_main() {
  if [[ "${1:-}" == "--json" && $# -eq 1 ]]; then
    _status_json
    return $?
  fi
  if (( $# > 0 )); then
    log_error "Usage: karnel status [--json]"
    return 2
  fi

  echo
  box "Karnel Status"
  echo

  local -a services=()

  # Disk
  local disk
  disk=$(df -h "$HOME" | awk 'NR==2 {print $4}')
  log_success "Disk free: $disk"

  # RAM
  if [[ -f /proc/meminfo ]]; then
    local total_kb free_kb
    total_kb=$(grep MemTotal /proc/meminfo | awk '{print $2}')
    free_kb=$(grep MemAvailable /proc/meminfo | awk '{print $2}')
    log_success "RAM: $((total_kb/1024))MB total, $((free_kb/1024))MB free"
    if (( free_kb < 200000 )); then
      log_warn "Low memory"
    fi
  fi

  # Uptime
  if [[ -f /proc/uptime ]]; then
    local uptime_sec
    uptime_sec=$(awk '{print int($1)}' /proc/uptime)
    local days=$((uptime_sec / 86400))
    local hours=$(( (uptime_sec % 86400) / 3600 ))
    local mins=$(( (uptime_sec % 3600) / 60 ))
    log_info "Uptime: ${days}d ${hours}h ${mins}m"
  fi

  # PostgreSQL
  if command -v pg_ctl &>/dev/null; then
    if pg_isready -q 2>/dev/null; then
      log_success "PostgreSQL: RUNNING"
      services+=("pg")
    else
      log_warn "PostgreSQL: STOPPED"
    fi
  fi

  # code-server
  if command -v code-server &>/dev/null; then
    if pgrep -f "code-server" &>/dev/null; then
      log_success "code-server: RUNNING"
      services+=("code-server")
    else
      log_info "code-server: not started"
    fi
  fi

  # omni-route web
  if pgrep -f "omni-route-web" &>/dev/null; then
    log_success "omni-route: RUNNING"
    services+=("omni-route")
  fi

  # Robin OSINT
  import "@/tools/osint/robin/common"
  if [[ -d "$ROBIN_APP_DIR/.git" ]]; then
    if _robin_managed_process_running && _robin_http_healthy; then
      log_success "Robin: RUNNING (127.0.0.1:$ROBIN_PORT)"
      services+=("robin")
    else
      log_info "Robin: installed, not started"
    fi
  fi

  # Internet
  if command -v ping &>/dev/null; then
    if timeout 3 ping -c 1 -W 3 8.8.8.8 &>/dev/null; then
      log_success "Internet: OK"
    else
      log_warn "Internet: unreachable"
    fi
  fi

  # Karnel version
  log_success "Karnel: v$KARNEL_VERSION"

  # Last update check
  local last_check="$KARNEL_CACHE/last_version_check"
  if [[ -f "$last_check" ]]; then
    local check_time
    check_time=$(cat "$last_check" 2>/dev/null)
    local now
    now=$(date +%s)
    local age=$(( (now - check_time) / 86400 ))
    log_info "Last update check: ${age}d ago"
  fi

  echo
  local count=${#services[@]}
  if (( count > 0 )); then
    log_success "${count} service(s) running: ${services[*]}"
  else
    log_info "No services running"
  fi
  echo
}

_status_json() {
  local disk_free=""
  local total_kb="" available_kb=""
  local total_mb=null available_mb=null low_memory=null
  local uptime_seconds=null uptime_days=null uptime_hours=null uptime_minutes=null
  local postgresql_installed=false postgresql_running=false
  local code_server_installed=false code_server_running=false
  local omni_route_running=false robin_installed=false robin_running=false
  local internet_status="unknown"
  local last_check_days=null check_time now
  local -a running_services=()

  disk_free=$(df -h "$HOME" 2>/dev/null | awk 'NR == 2 { print $4; exit }') || disk_free=""

  if [[ -r /proc/meminfo ]]; then
    total_kb=$(awk '$1 == "MemTotal:" { print $2; exit }' /proc/meminfo 2>/dev/null)
    available_kb=$(awk '$1 == "MemAvailable:" { print $2; exit }' /proc/meminfo 2>/dev/null)
    if [[ "$total_kb" =~ ^[0-9]+$ ]]; then
      total_mb=$((total_kb / 1024))
    fi
    if [[ "$available_kb" =~ ^[0-9]+$ ]]; then
      available_mb=$((available_kb / 1024))
      low_memory=false
      (( available_kb < 200000 )) && low_memory=true
    fi
  fi

  if [[ -r /proc/uptime ]]; then
    local uptime_value
    uptime_value=$(awk 'NR == 1 { print int($1); exit }' /proc/uptime 2>/dev/null)
    if [[ "$uptime_value" =~ ^[0-9]+$ ]]; then
      uptime_seconds=$uptime_value
      uptime_days=$((uptime_value / 86400))
      uptime_hours=$(((uptime_value % 86400) / 3600))
      uptime_minutes=$(((uptime_value % 3600) / 60))
    fi
  fi

  if command -v pg_ctl &>/dev/null; then
    postgresql_installed=true
    if pg_isready -q 2>/dev/null; then
      postgresql_running=true
      running_services+=("pg")
    fi
  fi
  if command -v code-server &>/dev/null; then
    code_server_installed=true
    if pgrep -f "code-server" &>/dev/null; then
      code_server_running=true
      running_services+=("code-server")
    fi
  fi
  if pgrep -f "omni-route-web" &>/dev/null; then
    omni_route_running=true
    running_services+=("omni-route")
  fi

  import "@/tools/osint/robin/common"
  if [[ -d "$ROBIN_APP_DIR/.git" ]]; then
    robin_installed=true
    if _robin_managed_process_running >/dev/null 2>&1 && _robin_http_healthy >/dev/null 2>&1; then
      robin_running=true
      running_services+=("robin")
    fi
  fi

  if command -v ping &>/dev/null; then
    if timeout 3 ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1; then
      internet_status="reachable"
    else
      internet_status="unreachable"
    fi
  fi

  local last_check="$KARNEL_CACHE/last_version_check"
  if [[ -f "$last_check" ]]; then
    check_time=$(cat "$last_check" 2>/dev/null)
    if [[ "$check_time" =~ ^[0-9]+$ ]]; then
      now=$(date +%s)
      if [[ "$now" =~ ^[0-9]+$ ]]; then
        last_check_days=$(((now - check_time) / 86400))
      fi
    fi
  fi

  printf '{\n  "version":'
  _status_json_string "$KARNEL_VERSION"
  printf ',\n  "disk_free":'
  if [[ -n "$disk_free" ]]; then
    _status_json_string "$disk_free"
  else
    printf 'null'
  fi
  printf ',\n  "memory":{"total_mb":%s,"available_mb":%s,"low":%s}' "$total_mb" "$available_mb" "$low_memory"
  printf ',\n  "uptime":{"seconds":%s,"days":%s,"hours":%s,"minutes":%s}' \
    "$uptime_seconds" "$uptime_days" "$uptime_hours" "$uptime_minutes"
  printf ',\n  "services":{"postgresql":{"installed":%s,"running":%s},"code_server":{"installed":%s,"running":%s},"omni_route":{"running":%s},"robin":{"installed":%s,"running":%s}}' \
    "$postgresql_installed" "$postgresql_running" "$code_server_installed" "$code_server_running" \
    "$omni_route_running" "$robin_installed" "$robin_running"
  printf ',\n  "internet":'
  _status_json_string "$internet_status"
  printf ',\n  "last_update_check_days_ago":%s' "$last_check_days"
  printf ',\n  "running_services":['
  local first=true service
  for service in "${running_services[@]}"; do
    $first || printf ','
    first=false
    _status_json_string "$service"
  done
  printf ']\n}\n'
}

_status_json_string() {
  local value="$1" out_char i
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//$'\n'/\\n}"
  value="${value//$'\r'/\\r}"
  value="${value//$'\t'/\\t}"
  value="${value//$'\b'/\\b}"
  value="${value//$'\f'/\\f}"
  printf '"'
  for ((i = 0; i < ${#value}; i++)); do
    out_char="${value:$i:1}"
    if [[ "$out_char" < ' ' ]]; then
      printf '\\u%04x' "'${out_char}"
    else
      printf '%s' "$out_char"
    fi
  done
  printf '"'
}
