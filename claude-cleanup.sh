#!/usr/bin/env bash
#
# claude-cleanup - Passive cleanup daemon for orphaned Claude Code processes
#
# Detects and terminates:
# - MCP server processes (playwright, filesystem, claude-mem) with dead parent sessions
# - Background Claude sessions older than MAX_AGE_HOURS without TTY attachment
# - Processes orphaned to init (ppid=1)
#
# Usage: claude-cleanup.sh [--dry-run] [--verbose] [--once]
#

set -euo pipefail

# Configuration (can be overridden via environment)
MAX_AGE_HOURS="${CLAUDE_CLEANUP_MAX_AGE_HOURS:-4}"
CHECK_INTERVAL="${CLAUDE_CLEANUP_INTERVAL:-300}"  # 5 minutes
LOG_FILE="${CLAUDE_CLEANUP_LOG:-$HOME/.claude-cleanup.log}"
DRY_RUN="${CLAUDE_CLEANUP_DRY_RUN:-false}"
VERBOSE="${CLAUDE_CLEANUP_VERBOSE:-false}"
RUN_ONCE="${CLAUDE_CLEANUP_ONCE:-false}"

# Parse arguments
for arg in "$@"; do
    case $arg in
        --dry-run) DRY_RUN=true ;;
        --verbose) VERBOSE=true ;;
        --once) RUN_ONCE=true ;;
        --help)
            echo "Usage: claude-cleanup.sh [--dry-run] [--verbose] [--once]"
            echo ""
            echo "Environment variables:"
            echo "  CLAUDE_CLEANUP_MAX_AGE_HOURS  Max age before killing (default: 4)"
            echo "  CLAUDE_CLEANUP_INTERVAL       Check interval in seconds (default: 300)"
            echo "  CLAUDE_CLEANUP_LOG            Log file path"
            echo "  CLAUDE_CLEANUP_DRY_RUN        Don't actually kill (true/false)"
            echo "  CLAUDE_CLEANUP_VERBOSE        Verbose logging (true/false)"
            exit 0
            ;;
    esac
done

# Logging
log() {
    local level="$1"
    shift
    local msg="[$(date '+%Y-%m-%d %H:%M:%S')] [$level] $*"
    echo "$msg" >> "$LOG_FILE"
    if [[ "$VERBOSE" == "true" ]] || [[ "$level" == "ERROR" ]]; then
        echo "$msg" >&2
    fi
}

log_info() { log "INFO" "$@"; }
log_warn() { log "WARN" "$@"; }
log_error() { log "ERROR" "$@"; }
log_debug() { [[ "$VERBOSE" == "true" ]] && log "DEBUG" "$@" || true; }

# Get process age in hours
get_process_age_hours() {
    local pid="$1"
    local etime
    etime=$(ps -o etime= -p "$pid" 2>/dev/null | tr -d ' ') || return 1

    # Parse etime format: [[DD-]HH:]MM:SS
    local days=0 hours=0 mins=0 secs=0

    # Strip leading zeros to avoid octal interpretation (10# forces base 10)
    if [[ "$etime" =~ ^([0-9]+)-([0-9]+):([0-9]+):([0-9]+)$ ]]; then
        days=$((10#${BASH_REMATCH[1]}))
        hours=$((10#${BASH_REMATCH[2]}))
        mins=$((10#${BASH_REMATCH[3]}))
        secs=$((10#${BASH_REMATCH[4]}))
    elif [[ "$etime" =~ ^([0-9]+):([0-9]+):([0-9]+)$ ]]; then
        hours=$((10#${BASH_REMATCH[1]}))
        mins=$((10#${BASH_REMATCH[2]}))
        secs=$((10#${BASH_REMATCH[3]}))
    elif [[ "$etime" =~ ^([0-9]+):([0-9]+)$ ]]; then
        mins=$((10#${BASH_REMATCH[1]}))
        secs=$((10#${BASH_REMATCH[2]}))
    else
        return 1
    fi

    echo $(( (days * 24) + hours + (mins / 60) ))
}

# Check if process has a controlling TTY
has_tty() {
    local pid="$1"
    local tty
    tty=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ') || return 1
    [[ "$tty" != "?" ]] && [[ -n "$tty" ]]
}

# Check if parent process exists and is a Claude session
is_parent_alive() {
    local pid="$1"
    local ppid
    ppid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ') || return 1

    # ppid=1 means orphaned to init
    [[ "$ppid" != "1" ]] && kill -0 "$ppid" 2>/dev/null
}

# Kill a process safely with logging
safe_kill() {
    local pid="$1"
    local reason="$2"
    local cmd
    cmd=$(ps -o args= -p "$pid" 2>/dev/null | head -c 100) || cmd="unknown"

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY-RUN] Would kill PID $pid ($reason): $cmd"
        return 0
    fi

    log_info "Killing PID $pid ($reason): $cmd"

    # Try SIGTERM first, then SIGKILL after 5 seconds
    kill -TERM "$pid" 2>/dev/null || return 0

    local i=0
    while kill -0 "$pid" 2>/dev/null && [[ $i -lt 5 ]]; do
        sleep 1
        ((i++))
    done

    if kill -0 "$pid" 2>/dev/null; then
        log_warn "Process $pid didn't terminate, sending SIGKILL"
        kill -KILL "$pid" 2>/dev/null || true
    fi
}

# Find and clean orphaned MCP server processes
cleanup_mcp_servers() {
    local killed=0

    # Find mcp-server-playwright, mcp-server-filesystem, mcp-server.cjs processes
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local pid
        pid=$(echo "$line" | awk '{print $2}')

        if ! is_parent_alive "$pid"; then
            safe_kill "$pid" "orphaned MCP server (parent dead)"
            ((killed++))
        fi
    done < <(ps aux | grep -E "mcp-server-(playwright|filesystem)|mcp-server\.cjs" | grep -v grep || true)

    log_debug "MCP server cleanup: killed $killed processes"
    echo "$killed"
}

# Find and clean old background Claude sessions
cleanup_old_claude_sessions() {
    local killed=0
    local max_age="$MAX_AGE_HOURS"

    # Find claude processes without TTY that are old
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local pid
        pid=$(echo "$line" | awk '{print $2}')

        # Skip if has TTY (interactive session)
        if has_tty "$pid"; then
            log_debug "Skipping PID $pid (has TTY)"
            continue
        fi

        # Check age
        local age
        age=$(get_process_age_hours "$pid") || continue

        if [[ "$age" -ge "$max_age" ]]; then
            # Additional safety: don't kill if it's a subagent (--output-format stream-json)
            local cmd
            cmd=$(ps -o args= -p "$pid" 2>/dev/null) || continue

            if [[ "$cmd" =~ "--output-format stream-json" ]]; then
                # This is a subagent - check if its parent worker is alive
                if is_parent_alive "$pid"; then
                    log_debug "Skipping subagent PID $pid (parent alive)"
                    continue
                fi
            fi

            safe_kill "$pid" "old background session (${age}h > ${max_age}h threshold)"
            ((killed++))
        fi
    done < <(ps aux | grep -E "^$(whoami).*claude" | grep -v grep | grep -v "claude-cleanup" || true)

    log_debug "Old session cleanup: killed $killed processes"
    echo "$killed"
}

# Find processes orphaned to init (ppid=1)
cleanup_init_orphans() {
    local killed=0

    # Find claude/mcp processes with ppid=1
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local pid ppid
        pid=$(echo "$line" | awk '{print $1}')
        ppid=$(echo "$line" | awk '{print $2}')

        if [[ "$ppid" == "1" ]]; then
            safe_kill "$pid" "orphaned to init (ppid=1)"
            ((killed++))
        fi
    done < <(ps -eo pid,ppid,args | grep -E "claude|mcp-server" | grep -v grep | grep -v "claude-cleanup" || true)

    log_debug "Init orphan cleanup: killed $killed processes"
    echo "$killed"
}

# Main cleanup cycle
run_cleanup() {
    log_info "Starting cleanup cycle"

    local mcp_killed init_killed old_killed
    mcp_killed=$(cleanup_mcp_servers)
    init_killed=$(cleanup_init_orphans)
    old_killed=$(cleanup_old_claude_sessions)

    local total=$((mcp_killed + init_killed + old_killed))

    if [[ "$total" -gt 0 ]]; then
        log_info "Cleanup complete: killed $total processes (MCP: $mcp_killed, orphans: $init_killed, old: $old_killed)"
    else
        log_debug "Cleanup complete: no orphaned processes found"
    fi

    echo "$total"
}

# Report current status
report_status() {
    local mcp_count claude_count
    mcp_count=$(ps aux | grep -E "mcp-server-(playwright|filesystem)|mcp-server\.cjs" | grep -v grep | wc -l)
    claude_count=$(ps aux | grep -E "^$(whoami).*claude" | grep -v grep | grep -v "claude-cleanup" | wc -l)

    log_info "Current status: $claude_count Claude processes, $mcp_count MCP servers"
}

# Main loop
main() {
    log_info "Claude Cleanup daemon starting (max_age=${MAX_AGE_HOURS}h, interval=${CHECK_INTERVAL}s, dry_run=$DRY_RUN)"

    if [[ "$RUN_ONCE" == "true" ]]; then
        report_status
        run_cleanup
        report_status
        exit 0
    fi

    # Trap for clean shutdown
    trap 'log_info "Shutting down"; exit 0' SIGTERM SIGINT

    while true; do
        report_status
        run_cleanup
        sleep "$CHECK_INTERVAL"
    done
}

main
