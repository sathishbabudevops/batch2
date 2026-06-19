#!/usr/bin/env bash
# =============================================================================
# disk-monitor.sh  —  Monitor disk usage and archive old log files
#
# USAGE
#   sudo ./disk-monitor.sh [--dry-run] { --daemon | --once | --rollback }
#
# MODES
#   --daemon      Run indefinitely; check / every CHECK_INTERVAL seconds
#   --once        Single check, then exit
#   --rollback    Restore all archived files back to their original locations
#
# OPTIONS
#   --dry-run     Preview all actions without making any changes (all modes)
#   -h, --help    Print usage
#
# REQUIREMENTS
#   Ubuntu 22.04 | bash >=4.2 | gzip | find | df | sudo (NOPASSWD preferred)
# =============================================================================
set -euo pipefail

# =============================================================================
#  Configuration
# =============================================================================
readonly MONITOR_LOG="/var/log/disk-monitor.log"
readonly APP_LOG_DIR="/var/log/sysstat"
readonly ARCHIVE_DIR="/var/log/app/archive"
readonly PID_FILE="/var/run/disk-monitor.pid"
readonly ROLLBACK_MANIFEST="${ARCHIVE_DIR}/.rollback_manifest"
readonly LOCK_FILE="/tmp/disk-monitor.lock"

readonly WARN_THRESHOLD=8       # % — trigger archival when exceeded
readonly CRIT_THRESHOLD=90       # % — additionally alert to stdout
readonly CHECK_INTERVAL=300      # seconds between checks (daemon mode only)
readonly LOG_AGE_DAYS=1          # only archive files older than this many days
readonly MIN_ARCHIVE_FREE_MB=50  # abort archival if archive has less free space (MiB)

# =============================================================================
#  Runtime state  (mutated by parse_args)
# =============================================================================
DRY_RUN=false
MODE=""

# =============================================================================
#  Logging
#  Writes to stdout AND appends to MONITOR_LOG via sudo tee (root-owned dir).
# =============================================================================
log() {
    local level="$1"; shift
    local ts; ts="$(date '+%Y-%m-%d %H:%M:%S')"
    local line="[${ts}] [${level}] $*"
    echo "${line}"
    echo "${line}" | sudo tee -a "${MONITOR_LOG}" >/dev/null || true
}

# =============================================================================
#  Usage
# =============================================================================
usage() {
    cat <<EOF
Usage: $(basename "$0") [--dry-run] MODE

MODES
  --daemon      Run indefinitely, checking disk every ${CHECK_INTERVAL}s
  --once        Perform one check and exit
  --rollback    Decompress and restore all previously archived files, then exit

OPTIONS
  --dry-run     Preview actions without making changes (works with all modes)
  -h, --help    Show this message

EXAMPLES
  sudo $(basename "$0") --daemon
  sudo $(basename "$0") --daemon   --dry-run
  sudo $(basename "$0") --once
  sudo $(basename "$0") --once     --dry-run
  sudo $(basename "$0") --rollback
  sudo $(basename "$0") --rollback --dry-run

FILES
  Monitor log   : ${MONITOR_LOG}
  Archive dir   : ${ARCHIVE_DIR}
  Rollback list : ${ROLLBACK_MANIFEST}
  PID file      : ${PID_FILE}
EOF
}

# =============================================================================
#  Argument parsing
# =============================================================================
parse_args() {
    [[ $# -eq 0 ]] && { usage >&2; exit 1; }

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --daemon)   MODE="daemon"   ;;
            --once)     MODE="once"     ;;
            --rollback) MODE="rollback" ;;
            --dry-run)  DRY_RUN=true    ;;
            -h|--help)  usage; exit 0   ;;
            *)
                echo "ERROR: Unknown argument: '$1'" >&2
                usage >&2
                exit 1
                ;;
        esac
        shift
    done

    if [[ -z "${MODE}" ]]; then
        echo "ERROR: A mode flag (--daemon, --once, or --rollback) is required." >&2
        usage >&2
        exit 1
    fi
}

# =============================================================================
#  PID management  —  idempotency guard
#
#  Uses flock(1) to make the check-and-register step atomic, eliminating the
#  TOCTOU race where two processes both pass the PID check before either writes
#  its PID.  fd 9 stays open for the entire process lifetime; the kernel
#  releases the exclusive lock automatically on exit (even on crash/kill).
# =============================================================================

acquire_instance_lock() {
    # Open (or create) the lock file on fd 9.
    # Running as root so no sudo needed for /var/run writes.
    exec 9>"${LOCK_FILE}"

    # -n : non-blocking — fail immediately if another live instance holds the lock.
    if ! flock -n 9; then
        local existing_pid=""
        [[ -f "${PID_FILE}" ]] && existing_pid="$(<"${PID_FILE}")"
        echo "ERROR: disk-monitor is already running${existing_pid:+ (PID ${existing_pid})}. Exiting." >&2
        exit 1
    fi

    # We hold the exclusive lock — safe to write PID now.
    echo "$$" | sudo tee "${PID_FILE}" >/dev/null
    log "INFO" "Registered PID $$ in ${PID_FILE}."
}

deregister_pid() {
    flock -u 9  2>/dev/null || true   # release advisory lock
    exec 9>&-   2>/dev/null || true   # close fd
    sudo rm -f "${PID_FILE}"  2>/dev/null || true
    rm -f "${LOCK_FILE}" 2>/dev/null || true
}

# =============================================================================
#  Graceful shutdown  —  signal + exit handling
# =============================================================================
_stopped=false

_on_exit() {
    ${_stopped} && return 0
    _stopped=true
    deregister_pid
    log "INFO" "Disk monitor stopped (PID $$)."
}

_on_signal() {
    log "INFO" "Shutdown signal received. Exiting cleanly."
    exit 0    # fires EXIT trap -> _on_exit
}

trap _on_exit EXIT
trap _on_signal TERM INT HUP

# =============================================================================
#  Archive directory validation
#  Creates the archive dir if missing and verifies minimum free space.
# =============================================================================
ensure_archive_dir() {
    if [[ ! -d "${ARCHIVE_DIR}" ]]; then
        if [[ "${DRY_RUN}" == true ]]; then
            log "DRY-RUN" "Archive dir ${ARCHIVE_DIR} does not exist — would create it."
            return 0
        fi
        sudo mkdir -p "${ARCHIVE_DIR}"
        log "INFO" "Created archive directory: ${ARCHIVE_DIR}"
    fi

    # df -m: sizes in 1-MiB blocks without a unit suffix on Linux; $4 = Available
    local free_mb
    free_mb="$(df -m "${ARCHIVE_DIR}" | awk 'NR==2 { print $4 }')"

    if (( free_mb < MIN_ARCHIVE_FREE_MB )); then
        log "ERROR" "Archive dir has only ${free_mb} MiB free (minimum: ${MIN_ARCHIVE_FREE_MB} MiB). Skipping archival this cycle."
        return 1
    fi

    log "INFO" "Archive dir OK — ${free_mb} MiB available."
    return 0
}

# =============================================================================
#  Disk usage query
# =============================================================================
get_disk_usage() {
    # Returns an integer, e.g. 73
    df / | awk 'NR==2 { gsub(/%/,"",$5); print $5 }'
}

# =============================================================================
#  compress_and_archive <src>
#
#  Compresses one log file and moves it to ARCHIVE_DIR.
#  No explicit 'rm' is used — the original is MOVED, never deleted.
#
#  File layout after archival:
#    ARCHIVE_DIR/<fname>.gz    — gzip-compressed copy
#    ARCHIVE_DIR/<fname>.orig  — original uncompressed file (moved, not deleted)
#
#  Manifest entry (tab-delimited):
#    <original_path>  <dest_gz>  <dest_orig>
# =============================================================================
compress_and_archive() {
    local src="$1"
    local fname; fname="$(basename "${src}")"
    local dest_gz="${ARCHIVE_DIR}/${fname}.gz"
    local dest_orig="${ARCHIVE_DIR}/${fname}.orig"

    # Idempotency: skip files that have already been archived this run
    if [[ -f "${dest_gz}" ]]; then
        log "INFO" "Already archived — skipping: ${src}"
        return 0
    fi

    if [[ "${DRY_RUN}" == true ]]; then
        log "DRY-RUN" "Would compress+move: ${src}"
        log "DRY-RUN" "  -> compressed : ${dest_gz}"
        log "DRY-RUN" "  -> original   : ${dest_orig}"
        return 0
    fi

    # Compress to a temp file so an interrupted gzip never leaves a partial .gz
    local tmp_gz
    tmp_gz="$(mktemp /tmp/disk-monitor-XXXXXX.gz)"

    if ! gzip -c "${src}" > "${tmp_gz}"; then
        log "ERROR" "gzip failed for '${src}'. Removing temp file and skipping."
        rm -f "${tmp_gz}"
        return 1
    fi

    sudo mv "${tmp_gz}" "${dest_gz}"   # install compressed archive atomically
    sudo mv "${src}"    "${dest_orig}" # move original out (no rm — only mv)

    # Record both paths for rollback (tab-delimited; handles spaces in paths)
    printf '%s\t%s\t%s\n' "${src}" "${dest_gz}" "${dest_orig}" \
        | sudo tee -a "${ROLLBACK_MANIFEST}" >/dev/null

    log "INFO" "Archived '${fname}' -> ${dest_gz}  (original kept as ${dest_orig})"
}

# =============================================================================
#  run_check  —  one complete disk-usage check + archival cycle
# =============================================================================
run_check() {
    local usage
    usage="$(get_disk_usage)"
    log "INFO" "/ disk usage: ${usage}%"

    # Critical alert: written to stdout so cron/systemd/terminal always sees it
    if (( usage >= CRIT_THRESHOLD )); then
        echo "*** ALERT [$(date '+%Y-%m-%d %H:%M:%S')]: Disk usage ${usage}% — CRITICAL threshold (${CRIT_THRESHOLD}%) exceeded! ***"
        log "ALERT" "CRITICAL: disk at ${usage}% (threshold: ${CRIT_THRESHOLD}%)"
    fi

    if (( usage < WARN_THRESHOLD )); then
        log "INFO" "Usage ${usage}% is below warn threshold (${WARN_THRESHOLD}%). No action needed."
        return 0
    fi

    log "WARN" "Usage ${usage}% >= ${WARN_THRESHOLD}%. Scanning ${APP_LOG_DIR} for logs older than ${LOG_AGE_DAYS} days..."

    if [[ ! -d "${APP_LOG_DIR}" ]]; then
        log "WARN" "Source dir '${APP_LOG_DIR}' does not exist. Nothing to archive."
        return 0
    fi

    # Non-fatal: if the archive dir is unavailable, skip archival but keep monitoring
    ensure_archive_dir || return 0

    local files_found=0
    local bytes_total=0
    local file fsize

    # -mmin is used instead of -mtime because -mtime truncates fractional days,
    # making "-mtime +1" require >=48 h rather than the expected >=24 h.
    # -mmin +N*1440 compares raw elapsed minutes with no rounding artefacts.
    local age_minutes=$(( LOG_AGE_DAYS * 24 * 60 ))

    while IFS= read -r -d '' file; do
        fsize="$(stat -c '%s' "${file}" 2>/dev/null || echo 0)"
        if compress_and_archive "${file}"; then
            (( bytes_total += fsize )) || true
        fi
        (( files_found++ )) || true
    done < <(
        find "${APP_LOG_DIR}" \
            -maxdepth 1 \
            -type f \
            -name "*" \
            -mmin +"${age_minutes}" \
            -print0 2>/dev/null
    )

    local pfx=""; [[ "${DRY_RUN}" == true ]] && pfx="[DRY-RUN] "
    log "INFO" "${pfx}Scan complete — ${files_found} file(s) matched, ${bytes_total} byte(s) eligible."
}

# =============================================================================
#  rollback  —  decompress and restore all previously archived files
# =============================================================================
rollback() {
    log "INFO" "=== Rollback started (dry-run=${DRY_RUN}) ==="

    # Warn (non-blocking) if the monitor is still running — race condition risk
    if [[ -f "${PID_FILE}" ]]; then
        local running_pid
        running_pid="$(<"${PID_FILE}")"
        if kill -0 "${running_pid}" 2>/dev/null; then
            log "WARN" "disk-monitor is still running (PID ${running_pid})!"
            echo "WARNING: Stop the monitor before rollback to avoid conflicts." >&2
            echo "         sudo kill ${running_pid}" >&2
        fi
    fi

    if [[ ! -f "${ROLLBACK_MANIFEST}" ]]; then
        log "WARN" "No manifest found at '${ROLLBACK_MANIFEST}'. Nothing to restore."
        return 0
    fi

    local restored=0 skipped=0
    local original dest_gz dest_orig

    # The '|| [[ -n "${original:-}" ]]' handles a missing trailing newline on the last entry
    while IFS=$'\t' read -r original dest_gz dest_orig || [[ -n "${original:-}" ]]; do
        # Skip blank or malformed lines
        [[ -z "${original:-}" || -z "${dest_gz:-}" ]] && continue

        if [[ "${DRY_RUN}" == true ]]; then
            log "DRY-RUN" "Would restore: ${dest_gz} -> ${original}"
            (( restored++ )) || true
            continue
        fi

        if [[ ! -f "${dest_gz}" ]]; then
            log "WARN" "Archived .gz not found: '${dest_gz}'. Skipping restore for '${original}'."
            (( skipped++ )) || true
            continue
        fi

        # Re-create the original directory if it was removed
        sudo mkdir -p "$(dirname "${original}")"

        # Decompress archived .gz back to the original path
        sudo gunzip -c "${dest_gz}" | sudo tee "${original}" >/dev/null
        log "INFO" "Restored: ${dest_gz} -> ${original}"

        # Remove the archived copies now that restore is confirmed
        sudo rm -f "${dest_gz}"
        [[ -n "${dest_orig:-}" && -f "${dest_orig:-}" ]] && sudo rm -f "${dest_orig}"

        (( restored++ )) || true
    done < "${ROLLBACK_MANIFEST}"

    if [[ "${DRY_RUN}" == false ]]; then
        sudo rm -f "${ROLLBACK_MANIFEST}"
        log "INFO" "=== Rollback complete — restored: ${restored}, skipped: ${skipped} ==="
    else
        log "DRY-RUN" "=== Rollback preview done — would restore: ${restored} file(s) ==="
    fi
}

# =============================================================================
#  Entry point
# =============================================================================
main() {
    parse_args "$@"

    case "${MODE}" in

        rollback)
            rollback
            ;;

        once)
            acquire_instance_lock
            log "INFO" "=== One-time check started (dry-run=${DRY_RUN}) ==="
            run_check
            log "INFO" "=== One-time check complete ==="
            ;;

        daemon)
            acquire_instance_lock
            log "INFO" "=== Daemon started (PID=$$, interval=${CHECK_INTERVAL}s, dry-run=${DRY_RUN}) ==="
            while true; do
                run_check || log "ERROR" "run_check failed — will retry in ${CHECK_INTERVAL}s."
                sleep "${CHECK_INTERVAL}"
            done
            ;;

    esac
}

main "$@"
