#!/usr/bin/env bash
set -uo pipefail

# ======================================================================
# connectivity-check.sh
# Validates network connectivity after a change window.
# Run as: labadmin (sudo required for log file creation/writes)
# ======================================================================

LOG_FILE="/var/log/connectivity-check.log"
DRY_RUN="false"
CRITICAL_ONLY="false"

PASSED=0
FAILED=0
SKIPPED=0
CRITICAL_FAILED=0

usage() {
  cat <<'EOF'
Usage:
  connectivity-check.sh [OPTIONS]

Options:
  --dry-run        Print what checks would run without executing them
  --critical-only  Skip non-critical checks (app server, DB server, port checks, tc qdisc)
  -h, --help       Show this help message and exit

Critical checks : gateway ping (10.0.0.1), self ping (10.0.0.4),
                  internet ping (8.8.8.8), DNS (google.com), default route
Non-critical    : app server ping (10.0.1.10), DB server ping (10.0.2.10),
                  port checks (PostgreSQL 5432, app health 8080), tc qdisc on eth0
EOF
}

log() {
  local message="$1"
  local timestamp
  timestamp="$(date '+%Y-%m-%d %H:%M:%S%z')"
  local entry="${timestamp} ${message}"
  echo "${entry}"
  if [ "${DRY_RUN}" = "false" ]; then
    if ! echo "${entry}" | sudo tee -a "${LOG_FILE}" > /dev/null; then
      echo "WARNING: Failed to write to log file ${LOG_FILE}" >&2
    fi
  fi
}

ensure_log_file() {
  if [ "${DRY_RUN}" = "true" ]; then
    echo "DRY-RUN: would create ${LOG_FILE} with sudo if not present"
    return
  fi
  if ! sudo touch "${LOG_FILE}"; then
    echo "ERROR: Cannot create log file ${LOG_FILE}" >&2
    exit 1
  fi
  if ! sudo chmod 0644 "${LOG_FILE}"; then
    echo "ERROR: Cannot set permissions on ${LOG_FILE}" >&2
    exit 1
  fi
}

record_result() {
  local label="$1"
  local result="$2"
  local is_critical="$3"
  local detail="${4:-}"

  local prefix
  case "${result}" in
    PASS)
      prefix="[PASS]"
      PASSED=$((PASSED + 1))
      ;;
    FAIL)
      prefix="[FAIL]"
      FAILED=$((FAILED + 1))
      if [ "${is_critical}" = "true" ]; then
        CRITICAL_FAILED=$((CRITICAL_FAILED + 1))
      fi
      ;;
    SKIP)
      prefix="[SKIP]"
      SKIPPED=$((SKIPPED + 1))
      ;;
  esac

  local message="${prefix} ${label}"
  if [ -n "${detail}" ]; then
    message="${message} — ${detail}"
  fi
  log "${message}"
}

# ----------------------------------------------------------------------
# Check functions
# ----------------------------------------------------------------------

check_ping() {
  local host="$1"
  local label="$2"
  local is_critical="$3"

  if [ "${DRY_RUN}" = "true" ]; then
    echo "DRY-RUN: would run: ping -c3 -W5 ${host}"
    record_result "Ping ${label} (${host})" "SKIP" "${is_critical}" "dry-run"
    return
  fi

  if [ "${CRITICAL_ONLY}" = "true" ] && [ "${is_critical}" = "false" ]; then
    record_result "Ping ${label} (${host})" "SKIP" "${is_critical}" "non-critical, skipped by --critical-only"
    return
  fi

  local exit_code
  ping -c3 -W5 "${host}" > /dev/null 2>&1
  exit_code=$?

  if [ "${exit_code}" -eq 0 ]; then
    record_result "Ping ${label} (${host})" "PASS" "${is_critical}"
  else
    record_result "Ping ${label} (${host})" "FAIL" "${is_critical}" "ping exited with code ${exit_code}"
  fi
}

check_port() {
  local host="$1"
  local port="$2"
  local label="$3"

  if [ "${DRY_RUN}" = "true" ]; then
    echo "DRY-RUN: would run: nc -zv -w5 ${host} ${port}"
    record_result "Port check ${label} (${host}:${port})" "SKIP" "false" "dry-run"
    return
  fi

  if [ "${CRITICAL_ONLY}" = "true" ]; then
    record_result "Port check ${label} (${host}:${port})" "SKIP" "false" "non-critical, skipped by --critical-only"
    return
  fi

  local exit_code
  nc -zv -w5 "${host}" "${port}" > /dev/null 2>&1
  exit_code=$?

  if [ "${exit_code}" -eq 0 ]; then
    record_result "Port check ${label} (${host}:${port})" "PASS" "false"
  else
    record_result "Port check ${label} (${host}:${port})" "FAIL" "false" "nc exited with code ${exit_code}"
  fi
}

check_dns() {
  local target="google.com"

  if [ "${DRY_RUN}" = "true" ]; then
    echo "DRY-RUN: would run: timeout 5 nslookup ${target}"
    record_result "DNS resolution (${target})" "SKIP" "true" "dry-run"
    return
  fi

  local exit_code
  timeout 5 nslookup "${target}" > /dev/null 2>&1
  exit_code=$?

  if [ "${exit_code}" -eq 0 ]; then
    record_result "DNS resolution (${target})" "PASS" "true"
  else
    record_result "DNS resolution (${target})" "FAIL" "true" "nslookup exited with code ${exit_code}"
  fi
}

check_default_route() {
  if [ "${DRY_RUN}" = "true" ]; then
    echo "DRY-RUN: would run: ip route show | grep '^default'"
    record_result "Default route exists" "SKIP" "true" "dry-run"
    return
  fi

  local route_output
  local ip_exit
  route_output="$(ip route show 2>&1)"
  ip_exit=$?

  if [ "${ip_exit}" -ne 0 ]; then
    record_result "Default route exists" "FAIL" "true" "ip route show exited with code ${ip_exit}"
    return
  fi

  if echo "${route_output}" | grep -q "^default"; then
    record_result "Default route exists" "PASS" "true"
  else
    record_result "Default route exists" "FAIL" "true" "no default route found in routing table"
  fi
}

check_tc_qdisc() {
  if [ "${DRY_RUN}" = "true" ]; then
    echo "DRY-RUN: would run: tc qdisc show dev eth0 (check for netem)"
    record_result "TC qdisc no artificial latency (eth0)" "SKIP" "false" "dry-run"
    return
  fi

  if [ "${CRITICAL_ONLY}" = "true" ]; then
    record_result "TC qdisc no artificial latency (eth0)" "SKIP" "false" "non-critical, skipped by --critical-only"
    return
  fi

  local qdisc_output
  local tc_exit
  qdisc_output="$(tc qdisc show dev eth0 2>&1)"
  tc_exit=$?

  if [ "${tc_exit}" -ne 0 ]; then
    record_result "TC qdisc no artificial latency (eth0)" "FAIL" "false" "tc command exited with code ${tc_exit}"
    return
  fi

  if echo "${qdisc_output}" | grep -q "netem"; then
    record_result "TC qdisc no artificial latency (eth0)" "FAIL" "false" "netem qdisc detected — artificial latency may be active"
  else
    record_result "TC qdisc no artificial latency (eth0)" "PASS" "false" "no netem detected on eth0"
  fi
}

print_summary() {
  local total=$((PASSED + FAILED + SKIPPED))
  log "=============================================="
  log "Connectivity Check Summary"
  log "  Total   : ${total}"
  log "  Passed  : ${PASSED}"
  log "  Failed  : ${FAILED}"
  log "  Skipped : ${SKIPPED}"
  if [ "${CRITICAL_FAILED}" -gt 0 ]; then
    log "  Critical failures: ${CRITICAL_FAILED}"
  fi
  log "=============================================="
}

# ----------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------

main() {
  ensure_log_file
  log "=============================================="
  log "Connectivity check started (pid=$$, dry_run=${DRY_RUN}, critical_only=${CRITICAL_ONLY})"

  # Step 1: Critical infrastructure pings
  check_ping "10.0.0.1" "gateway"  "true"
  check_ping "10.0.0.4" "self"     "true"
  check_ping "8.8.8.8"  "internet" "true"

  # Step 2: Non-critical server pings (may fail if not yet provisioned)
  check_ping "10.0.1.10" "app server" "false"
  check_ping "10.0.2.10" "DB server"  "false"

  # Step 3: Non-critical port checks (may fail if not yet provisioned)
  check_port "10.0.2.10" "5432" "PostgreSQL"
  check_port "10.0.1.10" "8080" "app health"

  # Step 4: DNS resolution (critical)
  check_dns

  # Step 5: Default route (critical)
  check_default_route

  # Step 6: TC qdisc check for artificial latency on eth0 (non-critical)
  check_tc_qdisc

  print_summary

  if [ "${CRITICAL_FAILED}" -gt 0 ]; then
    log "Result: ${CRITICAL_FAILED} critical check(s) failed — exiting with code 1"
    exit 1
  fi

  log "Result: all critical checks passed — exiting with code 0"
  exit 0
}

# ----------------------------------------------------------------------
# Argument parsing
# ----------------------------------------------------------------------

for arg in "$@"; do
  case "${arg}" in
    --dry-run)
      DRY_RUN="true"
      ;;
    --critical-only)
      CRITICAL_ONLY="true"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      usage >&2
      exit 1
      ;;
  esac
done

main
