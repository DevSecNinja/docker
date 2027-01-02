#!/usr/bin/env bash
# azure-idle-reporter: reports whether this Azure VM is idle through two tags on
# the VM, so an external function can deallocate it after a quiet period.
#
#   IdleHeartbeat  UTC time of every successful run
#   IdleSince      UTC time the VM became idle; removed while it is busy
#
# With --clear (run at shutdown) it only removes IdleSince, best effort, with
# short timeouts: a guest reboot is invisible to the Azure control plane.
#
# The VM is busy when any check below finds activity. A check that cannot run
# counts as busy. When the clock is not synchronised, or IMDS or ARM fails,
# nothing is written: the heartbeat goes stale and the function leaves the VM
# alone. The script never writes or removes any other tag.
set -uo pipefail

config_file=${AZURE_IDLE_REPORTER_CONFIG:-/etc/azure-idle-reporter.conf}

# Defaults; the config file overrides them.
IMDS_URL="http://169.254.169.254"
ARM_URL="https://management.azure.com"
STATE_DIR="/run/azure-idle-reporter"
CHECK_SESSIONS=1
BUSY_PORTS="22"
PROCESS_USER=""
PROCESS_NAMES="copilot claude codex opencode gemini aider"
ORCA_USER=""
ORCA_CLI="/opt/orca-server/bin/orca-ide"
LOAD_THRESHOLD="0.5"
LOADAVG_FILE="/proc/loadavg"
REQUIRE_TIME_SYNC=1
HEARTBEAT_TAG="IdleHeartbeat"
IDLE_SINCE_TAG="IdleSince"
CURL_TIMEOUT=20
CLEAR_TIMEOUT=5

if [ -r "${config_file}" ]; then
    # shellcheck source=/dev/null
    . "${config_file}"
fi

log() {
    echo "$*"
}

busy_reasons=()

busy() {
    busy_reasons+=("$1")
}

# Login sessions only: systemd also registers "manager" sessions for the user
# managers of lingering accounts (such as orca), which run without anyone
# logged in.
check_sessions() {
    local sessions id class count=0
    if ! sessions=$(loginctl list-sessions --no-legend 2>/dev/null); then
        busy "sessions: loginctl failed"
        return
    fi
    while read -r id _; do
        [ -n "${id}" ] || continue
        if ! class=$(loginctl show-session "${id}" --property=Class --value 2>/dev/null); then
            busy "sessions: cannot read session ${id}"
            return
        fi
        case ${class} in
        user*) count=$((count + 1)) ;;
        *) ;;
        esac
    done <<<"${sessions}"
    if [ "${count}" -gt 0 ]; then
        busy "sessions: ${count} logged-in session(s)"
    fi
}

check_ports() {
    local filter="" port
    for port in ${BUSY_PORTS}; do
        filter+="${filter:+ or }sport = :${port}"
    done
    [ -n "${filter}" ] || return
    local connections
    if ! connections=$(ss -Htn state established "( ${filter} )" 2>/dev/null); then
        busy "ports: ss failed"
        return
    fi
    local count
    count=$(grep -c . <<<"${connections}")
    if [ "${count}" -gt 0 ]; then
        busy "ports: ${count} established connection(s) on ${BUSY_PORTS// /,}"
    fi
}

check_processes() {
    [ -n "${PROCESS_USER}" ] || return
    local names name pattern pids rc=0 entrypoints=()
    names=$(tr ' ' '|' <<<"${PROCESS_NAMES}")
    # npm packages whose entrypoint script is not named after the CLI.
    for name in ${PROCESS_NAMES}; do
        case ${name} in
        claude) entrypoints+=('node_modules/@anthropic-ai/claude-code/cli\.js') ;;
        copilot) entrypoints+=('node_modules/@github/copilot/npm-loader\.js') ;;
        *) ;;
        esac
    done
    # Only the executable ("copilot ...", "/path/to/claude.exe ...") or the
    # script an interpreter runs ("node --flag /path/to/codex.js ...", or a
    # package entrypoint above) counts, so a leftover "tail -f .../copilot"
    # does not keep the VM busy.
    pattern="^([^ ]*/)?((node|nodejs|bun|deno|python[0-9.]*)( +-[^ ]+)* +([^ ]*/)?)?(${names})(\.[cm]?js|\.exe)?( |$)"
    if [ "${#entrypoints[@]}" -gt 0 ]; then
        pattern="${pattern}|^([^ ]*/)?(node|nodejs|bun|deno)( +-[^ ]+)* +([^ ]*/)?($(
            IFS='|'
            echo "${entrypoints[*]}"
        ))( |$)"
    fi
    pids=$(pgrep -u "${PROCESS_USER}" -f -- "${pattern}") || rc=$?
    case ${rc} in
    0) busy "processes: agent CLI running as ${PROCESS_USER} (pid ${pids//$'\n'/,})" ;;
    1) ;;
    *) busy "processes: pgrep failed (${rc})" ;;
    esac
}

check_orca_agents() {
    [ -n "${ORCA_USER}" ] || return
    local uid
    if ! uid=$(id -u "${ORCA_USER}" 2>/dev/null); then
        busy "orca: unknown user ${ORCA_USER}"
        return
    fi
    local output count
    # One unfiltered listing: separate --state queries could each miss an
    # agent that moves from waiting to working between them.
    if ! output=$(runuser -u "${ORCA_USER}" -- env "XDG_RUNTIME_DIR=/run/user/${uid}" \
        timeout 30 "${ORCA_CLI}" agent list --json 2>/dev/null); then
        busy "orca: agent list failed"
        return
    fi
    # A truncated listing did not check every workspace, so it cannot prove
    # that nothing is working. An unknown state, or more than one JSON
    # document, counts as malformed.
    if ! count=$(jq -ser 'if length == 1 then .[0] else error("not one document") end
        | select(.ok == true and (.result.agents | type) == "array" and .result.truncated != true
        and all(.result.agents[]; .state | IN("working", "blocked", "waiting", "done")))
        | [.result.agents[] | select(.state != "done")] | length' <<<"${output}" 2>/dev/null) ||
        ! [[ "${count}" =~ ^[0-9]+$ ]]; then
        busy "orca: unexpected agent list output"
        return
    fi
    if [ "${count}" -gt 0 ]; then
        busy "orca: ${count} agent(s) working, blocked or waiting"
    fi
}

check_load() {
    local load15
    if ! load15=$(awk '{print $3}' "${LOADAVG_FILE}" 2>/dev/null) || [ -z "${load15}" ]; then
        busy "load: cannot read ${LOADAVG_FILE}"
        return
    fi
    # Not "load": gawk reserves that name and would fail, making every run busy.
    if ! awk -v cur="${load15}" -v max="${LOAD_THRESHOLD}" 'BEGIN { exit !(cur < max) }'; then
        busy "load: 15-minute load ${load15} >= ${LOAD_THRESHOLD}"
    fi
}

clock_synchronised() {
    [ "${REQUIRE_TIME_SYNC}" = "1" ] || return 0
    [ "$(timedatectl show --property=NTPSynchronized --value 2>/dev/null)" = "yes" ]
}

imds_get() {
    curl -fsS --max-time "${CURL_TIMEOUT}" -H "Metadata: true" "${IMDS_URL}$1"
}

# PATCH the VM's tags. The bearer token goes to curl through a file
# descriptor, so it never shows up in the process list.
arm_tags() {
    local operation=$1 tags=$2 body
    body=$(jq -cn --arg op "${operation}" --argjson tags "${tags}" '{operation: $op, properties: {tags: $tags}}')
    curl -fsS --max-time "${CURL_TIMEOUT}" -X PATCH \
        -K <(printf 'header = "Authorization: Bearer %s"\n' "${token}") \
        -H "Content-Type: application/json" \
        --data "${body}" \
        "${ARM_URL}${resource_id}/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" >/dev/null
}

# Shutdown: drop IdleSince so the VM does not come back with an old idle
# start. Never fails, so it cannot hold up the shutdown.
clear_idle_since() {
    CURL_TIMEOUT=${CLEAR_TIMEOUT}
    rm -f "${STATE_DIR}/idle-since"
    if ! token=$(imds_get "/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fmanagement.azure.com%2F" | jq -er '.access_token') ||
        ! resource_id=$(imds_get "/metadata/instance/compute/resourceId?api-version=2021-02-01&format=text") ||
        [ -z "${resource_id}" ]; then
        log "Shutdown: IMDS unavailable, ${IDLE_SINCE_TAG} not cleared"
        return 0
    fi
    if arm_tags Delete "{\"${IDLE_SINCE_TAG}\": \"\"}"; then
        log "Shutdown: cleared ${IDLE_SINCE_TAG}"
    else
        log "Shutdown: clearing ${IDLE_SINCE_TAG} failed"
    fi
    return 0
}

main() {
    if [ "${1:-}" = "--clear" ]; then
        clear_idle_since
        return
    fi
    if [ "${CHECK_SESSIONS}" = "1" ]; then
        check_sessions
    fi
    check_ports
    check_processes
    check_orca_agents
    check_load

    mkdir -p "${STATE_DIR}"
    local idle_since_file="${STATE_DIR}/idle-since" boot_marker="${STATE_DIR}/booted"

    local reason
    if [ "${#busy_reasons[@]}" -gt 0 ]; then
        for reason in "${busy_reasons[@]}"; do
            log "Busy: ${reason}"
        done
        # Forget the idle start at once, even if the tags cannot be updated
        # now, so a later idle run starts a new quiet period.
        rm -f "${idle_since_file}"
    else
        log "Idle: no sessions, connections, agents or load"
    fi

    if ! clock_synchronised; then
        log "Clock not synchronised: not updating tags"
        return 1
    fi

    if ! token=$(imds_get "/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fmanagement.azure.com%2F" | jq -er '.access_token'); then
        log "IMDS: no managed identity token: not updating tags"
        return 1
    fi
    if ! resource_id=$(imds_get "/metadata/instance/compute/resourceId?api-version=2021-02-01&format=text") || [ -z "${resource_id}" ]; then
        log "IMDS: no resource ID: not updating tags"
        return 1
    fi

    # After the clock check: NTP may step the clock while it syncs, and a
    # timestamp read before the check could be stored as IdleSince.
    local now
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)

    if [ "${#busy_reasons[@]}" -gt 0 ]; then
        # Clear IdleSince on every busy run, before the heartbeat: the local
        # state cannot prove the tag is absent (a write may have reached ARM
        # after curl gave up). If the delete fails, the heartbeat goes stale
        # instead of vouching for an old IdleSince.
        if ! arm_tags Delete "{\"${IDLE_SINCE_TAG}\": \"\"}"; then
            log "ARM: clearing ${IDLE_SINCE_TAG} failed: not updating the heartbeat"
            return 1
        fi
        touch "${boot_marker}"
        if ! arm_tags Merge "{\"${HEARTBEAT_TAG}\": \"${now}\"}"; then
            log "ARM: writing ${HEARTBEAT_TAG} failed"
            return 1
        fi
        log "Decision: busy, ${HEARTBEAT_TAG}=${now}"
        return 0
    fi

    # The state directory lives in /run, so it is empty after a boot: clear
    # the IdleSince tag once before the first idle report.
    if [ ! -e "${boot_marker}" ]; then
        if ! arm_tags Delete "{\"${IDLE_SINCE_TAG}\": \"\"}"; then
            log "ARM: clearing ${IDLE_SINCE_TAG} after boot failed: not updating tags"
            return 1
        fi
        rm -f "${idle_since_file}"
        touch "${boot_marker}"
        log "Boot: cleared ${IDLE_SINCE_TAG}"
    fi

    local idle_since
    idle_since=$(cat "${idle_since_file}" 2>/dev/null || true)
    if [ -z "${idle_since}" ]; then
        idle_since=${now}
    fi
    if ! arm_tags Merge "{\"${HEARTBEAT_TAG}\": \"${now}\", \"${IDLE_SINCE_TAG}\": \"${idle_since}\"}"; then
        log "ARM: writing ${HEARTBEAT_TAG} and ${IDLE_SINCE_TAG} failed"
        return 1
    fi
    echo "${idle_since}" >"${idle_since_file}"
    log "Decision: idle, ${IDLE_SINCE_TAG}=${idle_since}, ${HEARTBEAT_TAG}=${now}"
}

main "$@"
