#!/usr/bin/env bash
set -euo pipefail

HEALTH_URL="http://localhost:80"
CHECK_INTERVAL="30"
LOG_FILE="/var/log/payment-monitor.log"
PID_FILE="/tmp/payment-monitor.pid"
STATE_FILE="/tmp/payment-monitor.state"
RUN_LOCK_FILE="/tmp/payment-monitor-run.lock"
APACHE_SERVICE="apache2"
DRY_RUN="false"
RUN_LOOP="true"

usage() {
  cat <<'EOF'
Usage:
  payment-monitor.sh [--dry-run] --start
  payment-monitor.sh [--dry-run] --run
  payment-monitor.sh --stop
  payment-monitor.sh --rollback
  payment-monitor.sh --status

Options:
  --dry-run   Print and log actions without restarting/stopping/starting services
  --start     Start monitor as daemon (idempotent)
  --run       Run a single health check and exit
  --stop      Stop running monitor process
  --rollback  Stop monitor and restore original apache service state
  --status    Show monitor status
EOF
}

log() {
  local message="$1"
  local timestamp
  timestamp="$(date '+%Y-%m-%d %H:%M:%S%z')"
  if [ "$DRY_RUN" = "true" ]; then
    echo "[DRY-RUN] ${timestamp} ${message}"
  else
    echo "${timestamp} ${message}" | sudo tee -a "$LOG_FILE" >/dev/null
  fi
}

dry_log() {
  local message="$1"
  echo "DRY-RUN: ${message}"
  log "DRY-RUN: ${message}"
}

ensure_log_file() {
  if [ "$DRY_RUN" = "true" ]; then
    echo "DRY-RUN: would create ${LOG_FILE} if needed"
    return
  fi
  sudo touch "$LOG_FILE"
  sudo chmod 0644 "$LOG_FILE"
}

get_apache_state() {
  systemctl is-active "$APACHE_SERVICE" 2>/dev/null || true
}

save_original_state() {
  local state
  state="$(get_apache_state)"
  echo "${state}" > "$STATE_FILE"
  log "Saved original ${APACHE_SERVICE} state: ${state:-unknown}"
}

load_original_state() {
  if [ -f "$STATE_FILE" ]; then
    cat "$STATE_FILE"
    return
  fi
  echo "unknown"
}

is_monitor_running() {
  if [ ! -f "$PID_FILE" ]; then
    return 1
  fi

  local pid
  pid="$(cat "$PID_FILE")"

  if [ -z "$pid" ]; then
    return 1
  fi

  if kill -0 "$pid" >/dev/null 2>&1; then
    return 0
  fi

  rm -f "$PID_FILE"
  return 1
}

capture_thread_dump() {
  local dump_file
  dump_file="/tmp/apache-thread-dump-$(date '+%Y%m%d-%H%M%S').log"

  if [ "$DRY_RUN" = "true" ]; then
    dry_log "would capture Apache thread dump to ${dump_file}"
    return
  fi

  mapfile -t pids < <(pgrep -x "$APACHE_SERVICE" || true)

  if [ "${#pids[@]}" -eq 0 ]; then
    log "No ${APACHE_SERVICE} processes found for thread dump"
    return
  fi

  {
    echo "Thread dump for ${APACHE_SERVICE} at $(date '+%Y-%m-%d %H:%M:%S%z')"
    echo ""
  } >> "$dump_file"

  if command -v gdb >/dev/null 2>&1; then
    for pid in "${pids[@]}"; do
      {
        echo "===== PID ${pid} ====="
      } >> "$dump_file"
      sudo gdb -batch -ex "set pagination off" -ex "thread apply all bt" -p "$pid" 2>&1 | sudo tee -a "$dump_file" >/dev/null || true
      echo "" >> "$dump_file"
    done
  else
    for pid in "${pids[@]}"; do
      {
        echo "===== PID ${pid} (fallback: ps/proc) ====="
      } >> "$dump_file"
      ps -L -p "$pid" -o pid,tid,pcpu,stat,comm >> "$dump_file" 2>&1 || true
      if [ -r "/proc/${pid}/stack" ]; then
        sudo cat "/proc/${pid}/stack" 2>&1 | sudo tee -a "$dump_file" >/dev/null || true
      fi
      echo "" >> "$dump_file"
    done
  fi

  log "Captured Apache thread dump: ${dump_file}"
}

restart_apache() {
  if [ "$DRY_RUN" = "true" ]; then
    dry_log "would restart ${APACHE_SERVICE} via systemctl"
    return
  fi

  log "Restarting ${APACHE_SERVICE} via systemctl"
  sudo systemctl restart "$APACHE_SERVICE"
  log "Restart command completed for ${APACHE_SERVICE}"
}

rollback() {
  RUN_LOOP="false"

  local original_state
  local current_state

  original_state="$(load_original_state)"
  current_state="$(get_apache_state)"

  log "Rollback started. Original state=${original_state:-unknown}, current state=${current_state:-unknown}"

  if [ "$DRY_RUN" = "true" ]; then
    dry_log "would restore ${APACHE_SERVICE} state to ${original_state:-unknown}"
  else
    if [ "$original_state" = "active" ] && [ "$current_state" != "active" ]; then
      log "Rollback: starting ${APACHE_SERVICE} to restore active state"
      sudo systemctl start "$APACHE_SERVICE"
    elif [ "$original_state" != "active" ] && [ "$current_state" = "active" ]; then
      log "Rollback: stopping ${APACHE_SERVICE} to restore non-active state"
      sudo systemctl stop "$APACHE_SERVICE"
    else
      log "Rollback: no service state change required"
    fi
  fi

  rm -f "$PID_FILE"
  rm -f "$STATE_FILE"
  log "Rollback completed and monitor loop stopped"
}

check_health_once() {
  local status
  status="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "$HEALTH_URL" || echo "000")"

  if [ "$status" = "200" ]; then
    log "Health check OK (${HEALTH_URL}) status=${status}"
    return
  fi

  log "Health check failed (${HEALTH_URL}) status=${status}; capturing dump and restarting ${APACHE_SERVICE}"
  capture_thread_dump
  restart_apache
}

run_once() {
  (
    flock -n 9 || { echo "Health check already in progress; exiting"; exit 0; }
    ensure_log_file
    log "Single health check started (pid=$$, url=${HEALTH_URL}, dry_run=${DRY_RUN})"
    check_health_once
    log "Single health check completed"
  ) 9>"$RUN_LOCK_FILE"
}

run_loop() {
  if is_monitor_running; then
    local running_pid
    running_pid="$(cat "$PID_FILE")"
    echo "Monitor already running with pid=${running_pid}; exiting"
    return 0
  fi

  trap 'RUN_LOOP="false"' INT TERM

  ensure_log_file
  echo "$$" > "$PID_FILE"
  save_original_state

  log "Monitor daemon started with pid=$$, interval=${CHECK_INTERVAL}s, url=${HEALTH_URL}, dry_run=${DRY_RUN}"

  local elapsed=0
  while [ "$RUN_LOOP" = "true" ]; do
    check_health_once
    elapsed=0
    while [ "$elapsed" -lt "$CHECK_INTERVAL" ] && [ "$RUN_LOOP" = "true" ]; do
      sleep 1
      elapsed=$((elapsed + 1))
    done
  done

  log "Monitor daemon exited"
  rollback
}

start_daemon() {
  ensure_log_file

  if is_monitor_running; then
    local running_pid
    running_pid="$(cat "$PID_FILE")"
    log "Monitor already running with pid=${running_pid}; refusing to start duplicate"
    echo "Monitor already running with pid=${running_pid}"
    return 0
  fi

  if [ "$DRY_RUN" = "true" ]; then
    dry_log "would start monitor daemon"
    echo "DRY-RUN: monitor would start in background"
    return 0
  fi

  nohup "$0" --daemon >/dev/null 2>&1 &
  local new_pid
  new_pid="$!"
  log "Monitor daemon start requested with child pid=${new_pid}"
  echo "Monitor started (pid=${new_pid})"
}

stop_monitor() {
  if ! is_monitor_running; then
    echo "Monitor is not running"
    return 0
  fi

  local pid
  pid="$(cat "$PID_FILE")"

  if [ "$DRY_RUN" = "true" ]; then
    dry_log "would stop monitor pid=${pid}"
    echo "DRY-RUN: monitor stop requested"
    return 0
  fi

  kill -TERM "$pid"
  echo "Stop signal sent to monitor pid=${pid}"
}

show_status() {
  if is_monitor_running; then
    local pid
    pid="$(cat "$PID_FILE")"
    echo "Monitor is running (pid=${pid})"
  else
    echo "Monitor is not running"
  fi

  local state
  state="$(get_apache_state)"
  echo "${APACHE_SERVICE} state: ${state:-unknown}"
}

ACTION=""

for arg in "$@"; do
  case "$arg" in
    --dry-run)
      DRY_RUN="true"
      ;;
    --start)
      ACTION="start"
      ;;
    --run)
      ACTION="run"
      ;;
    --daemon)
      ACTION="daemon"
      ;;
    --stop)
      ACTION="stop"
      ;;
    --rollback)
      ACTION="rollback"
      ;;
    --status)
      ACTION="status"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}"
      usage
      exit 1
      ;;
  esac
done

if [ -z "$ACTION" ]; then
  usage
  exit 1
fi

case "$ACTION" in
  start)
    start_daemon
    ;;
  run)
    run_once
    ;;
  daemon)
    run_loop
    ;;
  stop)
    stop_monitor
    ;;
  rollback)
    stop_monitor
    rollback
    ;;
  status)
    show_status
    ;;
esac
