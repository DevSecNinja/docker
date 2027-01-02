#!/usr/bin/env bats
# Unit tests for the azure_idle_reporter script: the idle decision with mocked
# system commands, and the IMDS/ARM calls against a local HTTP stub.

setup_file() {
    # setup() skips every test without these; don't start the stub then.
    if ! command -v jq >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
        return 0
    fi
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    export REPO_ROOT
    export REPORTER="${REPO_ROOT}/ansible/roles/azure_idle_reporter/files/azure-idle-reporter.sh"
    export STUB_STATE="${BATS_FILE_TMPDIR}/stub"
    mkdir -p "${STUB_STATE}"
    python3 "${BATS_TEST_DIRNAME}/fixtures/azure-stub.py" "${STUB_STATE}" 3>&- &
    echo "$!" >"${BATS_FILE_TMPDIR}/stub.pid"
    for _ in $(seq 1 50); do
        [ -s "${STUB_STATE}/port" ] && break
        sleep 0.1
    done
    [ -s "${STUB_STATE}/port" ]
}

teardown_file() {
    kill "$(cat "${BATS_FILE_TMPDIR}/stub.pid")" 2>/dev/null || true
}

# Writes an executable stub that prints a file's content and exits with the
# code stored next to it (default 0).
make_stub() {
    local name=$1
    cat >"${STUBS}/${name}" <<EOF
#!/usr/bin/env bash
cat "${STUBS}/${name}.out" 2>/dev/null
exit "\$(cat "${STUBS}/${name}.rc" 2>/dev/null || echo 0)"
EOF
    chmod +x "${STUBS}/${name}"
}

setup() {
    if ! command -v jq >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
        skip "jq and python3 are required"
    fi
    rm -f "${STUB_STATE}"/requests.log "${STUB_STATE}"/fail-*

    STUBS="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "${STUBS}"
    for name in ss pgrep id timedatectl orca-ide; do
        make_stub "${name}"
    done
    # loginctl list-sessions prints the sessions file; show-session prints
    # the class stored for that session.
    cat >"${STUBS}/loginctl" <<EOF
#!/usr/bin/env bash
case "\$1" in
list-sessions)
    cat "${STUBS}/loginctl.sessions" 2>/dev/null
    exit "\$(cat "${STUBS}/loginctl.rc" 2>/dev/null || echo 0)"
    ;;
show-session)
    cat "${STUBS}/loginctl.class.\$2"
    ;;
*)
    exit 1
    ;;
esac
EOF
    chmod +x "${STUBS}/loginctl"
    echo 1 >"${STUBS}/pgrep.rc"
    echo 1001 >"${STUBS}/id.out"
    echo yes >"${STUBS}/timedatectl.out"
    echo '{"ok": true, "result": {"agents": []}}' >"${STUBS}/orca-ide.out"
    # runuser -u USER -- COMMAND...: run COMMAND as the current user
    cat >"${STUBS}/runuser" <<'EOF'
#!/usr/bin/env bash
while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done
shift
exec "$@"
EOF
    chmod +x "${STUBS}/runuser"

    echo "0.01 0.02 0.03 1/100 1234" >"${BATS_TEST_TMPDIR}/loadavg"
    export STATE="${BATS_TEST_TMPDIR}/state"
    export AZURE_IDLE_REPORTER_CONFIG="${BATS_TEST_TMPDIR}/reporter.conf"
    local port
    port=$(cat "${STUB_STATE}/port")
    cat >"${AZURE_IDLE_REPORTER_CONFIG}" <<EOF
IMDS_URL="http://127.0.0.1:${port}"
ARM_URL="http://127.0.0.1:${port}"
STATE_DIR="${STATE}"
BUSY_PORTS="22 6768"
PROCESS_USER="orca"
ORCA_USER="orca"
ORCA_CLI="${STUBS}/orca-ide"
LOADAVG_FILE="${BATS_TEST_TMPDIR}/loadavg"
LOAD_THRESHOLD="0.5"
EOF
}

# add_session <id> <class>: a logind session for the loginctl stub
add_session() {
    echo "$1 1001 orca - - $2 - no -" >>"${STUBS}/loginctl.sessions"
    echo "$2" >"${STUBS}/loginctl.class.$1"
}

run_reporter() {
    run env PATH="${STUBS}:${PATH}" bash "${REPORTER}"
}

# Prints the ARM request bodies, one compact JSON object per line.
requests() {
    jq -c '.body' "${STUB_STATE}/requests.log" 2>/dev/null
}

@test "idle reporter: first idle run after boot clears IdleSince, then sets IdleSince and IdleHeartbeat" {
    run_reporter
    [ "$status" -eq 0 ]
    [[ "$output" == *"Decision: idle"* ]]
    run requests
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[0]}" = '{"operation":"Delete","properties":{"tags":{"IdleSince":""}}}' ]
    local heartbeat idle_since
    heartbeat=$(jq -r '.properties.tags.IdleHeartbeat' <<<"${lines[1]}")
    idle_since=$(jq -r '.properties.tags.IdleSince' <<<"${lines[1]}")
    [ "$(jq -r '.operation' <<<"${lines[1]}")" = "Merge" ]
    [ "${idle_since}" = "${heartbeat}" ]
}

@test "idle reporter: stays idle and keeps the original IdleSince" {
    run_reporter
    first_since=$(requests | tail -n 1 | jq -r '.properties.tags.IdleSince')
    sleep 1
    rm -f "${STUB_STATE}/requests.log"
    run_reporter
    [ "$status" -eq 0 ]
    run requests
    [ "${#lines[@]}" -eq 1 ]
    [ "$(jq -r '.properties.tags.IdleSince' <<<"${lines[0]}")" = "${first_since}" ]
    [ "$(jq -r '.properties.tags.IdleHeartbeat' <<<"${lines[0]}")" != "${first_since}" ]
}

@test "idle reporter: turning busy clears IdleSince before writing the heartbeat" {
    run_reporter
    rm -f "${STUB_STATE}/requests.log"
    add_session 2 user
    run_reporter
    [ "$status" -eq 0 ]
    [[ "$output" == *"Busy: sessions: 1 logged-in session(s)"* ]]
    run requests
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[0]}" = '{"operation":"Delete","properties":{"tags":{"IdleSince":""}}}' ]
    [ "$(jq -c '.properties.tags | keys' <<<"${lines[1]}")" = '["IdleHeartbeat"]' ]
    [ ! -e "${STATE}/idle-since" ]
}

@test "idle reporter: each check on its own makes the VM busy" {
    local check
    for check in session port process orca load; do
        rm -f "${STUBS}"/*.out.busy
        rm -f "${STUBS}"/loginctl.sessions "${STUBS}"/loginctl.class.*
        echo "" >"${STUBS}/ss.out"
        echo 1 >"${STUBS}/pgrep.rc"
        echo '{"ok": true, "result": {"agents": []}}' >"${STUBS}/orca-ide.out"
        echo "0.01 0.02 0.03 1/100 1234" >"${BATS_TEST_TMPDIR}/loadavg"
        case ${check} in
        session) add_session 3 user ;;
        port) echo "ESTAB 0 0 127.0.0.1:6768 127.0.0.1:50000" >"${STUBS}/ss.out" ;;
        process) echo 0 >"${STUBS}/pgrep.rc" && echo 4242 >"${STUBS}/pgrep.out" ;;
        orca) echo '{"ok": true, "result": {"agents": [{"id": "a", "state": "waiting"}], "truncated": false}}' >"${STUBS}/orca-ide.out" ;;
        load) echo "1.50 1.20 0.90 1/100 1234" >"${BATS_TEST_TMPDIR}/loadavg" ;;
        *) false ;;
        esac
        run_reporter
        [ "$status" -eq 0 ]
        [[ "$output" == *"Decision: busy"* ]] || {
            echo "check '${check}' did not make the VM busy: ${output}" >&2
            false
        }
    done
}

@test "idle reporter: only an agent CLI executable counts, not a file named after one" {
    # pgrep stub: match the script's pattern against the sample command lines.
    cat >"${STUBS}/pgrep" <<EOF
#!/usr/bin/env bash
grep -nE -- "\${@: -1}" "${STUBS}/cmdlines" | cut -d: -f1 | grep .
EOF
    local cmdline
    for cmdline in "tail -f /var/log/copilot" "less notes/claude" "vim codex" \
        "grep -r gemini /home/orca" "/bin/bash /home/orca/.copilot/run.sh" \
        "node /home/orca/project/cli.js" "node /home/orca/app/node_modules/other-tool/cli.js" \
        "node /usr/lib/node_modules/@github/copilot-docs/npm-loader.js" \
        "cat /usr/lib/node_modules/@anthropic-ai/claude-code/cli.js"; do
        echo "${cmdline}" >"${STUBS}/cmdlines"
        run_reporter
        [[ "$output" == *"Decision: idle"* ]] || {
            echo "'${cmdline}' made the VM busy: ${output}" >&2
            false
        }
    done
    for cmdline in "copilot --resume" \
        "/home/orca/.local/share/mise/installs/aqua-github-copilot-cli/1.0.125/copilot" \
        "node --no-warnings /usr/lib/node_modules/@openai/codex/bin/codex.js exec" \
        "/usr/bin/python3 /home/orca/.local/bin/aider" "python3 -m aider" \
        "/usr/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe --resume" \
        "node /usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js" \
        "node /usr/lib/node_modules/@github/copilot/npm-loader.js" \
        "node /usr/lib/node_modules/@google/gemini-cli/bundle/gemini.js"; do
        echo "${cmdline}" >"${STUBS}/cmdlines"
        run_reporter
        [[ "$output" == *"Busy: processes: agent CLI running as orca"* ]] || {
            echo "'${cmdline}' did not make the VM busy: ${output}" >&2
            false
        }
    done
}

@test "idle reporter: a check that cannot run counts as busy" {
    echo 1 >"${STUBS}/loginctl.rc"
    run_reporter
    [[ "$output" == *"Busy: sessions: loginctl failed"* ]]

    echo 0 >"${STUBS}/loginctl.rc"
    echo 1 >"${STUBS}/orca-ide.rc"
    run_reporter
    [[ "$output" == *"Busy: orca: agent list failed"* ]]

    echo 0 >"${STUBS}/orca-ide.rc"
    local listing
    for listing in '{"ok": false}' \
        '{"ok": true, "result": {"agents": [], "truncated": true}}' \
        '{"ok": true, "result": {"agents": null}}' \
        '{"ok": true, "result": {"agents": [{"id": "a"}]}}' \
        '{"ok": true, "result": {"agents": [{"id": "a", "state": "sleeping"}]}}' \
        '{"ok": true, "result": {"agents": [{"id": "a", "state": "working"}]}} {"ok": true, "result": {"agents": []}}' \
        '' \
        '{"ok": true, "result": {}}'; do
        echo "${listing}" >"${STUBS}/orca-ide.out"
        run_reporter
        [[ "$output" == *"Busy: orca: unexpected agent list output"* ]] || {
            echo "not busy for: ${listing}" >&2
            false
        }
    done
}

@test "idle reporter: an agent changing state between queries still counts as busy" {
    # orca-ide stub for an agent that moves from waiting to working: a
    # --state filter always misses it, the full listing shows it.
    cat >"${STUBS}/orca-ide" <<'EOF'
#!/usr/bin/env bash
if [[ " $* " == *" --state "* ]]; then
    echo '{"ok": true, "result": {"agents": [], "truncated": false}}'
else
    echo '{"ok": true, "result": {"agents": [{"id": "a", "state": "working"}], "truncated": false}}'
fi
EOF
    run_reporter
    [[ "$output" == *"Busy: orca: 1 agent(s) working, blocked or waiting"* ]]

    echo '{"ok": true, "result": {"agents": [{"id": "a", "state": "done"}], "truncated": false}}' >"${STUBS}/orca-ide.out"
    make_stub orca-ide
    run_reporter
    [[ "$output" == *"Decision: idle"* ]]
}

@test "idle reporter: manager sessions of lingering accounts do not count as logged in" {
    add_session c1 manager
    run_reporter
    [ "$status" -eq 0 ]
    [[ "$output" == *"Decision: idle"* ]]
    add_session 7 user
    run_reporter
    [[ "$output" == *"Busy: sessions: 1 logged-in session(s)"* ]]
}

@test "idle reporter: every busy run clears IdleSince, even without local idle state" {
    add_session 2 user
    run_reporter
    run_reporter
    run requests
    [ "${#lines[@]}" -eq 4 ]
    [ "${lines[0]}" = '{"operation":"Delete","properties":{"tags":{"IdleSince":""}}}' ]
    [ "$(jq -r '.operation' <<<"${lines[1]}")" = "Merge" ]
    [ "${lines[2]}" = '{"operation":"Delete","properties":{"tags":{"IdleSince":""}}}' ]
    [ "$(jq -r '.operation' <<<"${lines[3]}")" = "Merge" ]
}

@test "idle reporter: activity restarts the quiet period even when the tags cannot be updated" {
    run_reporter
    local first_since
    first_since=$(requests | tail -n 1 | jq -r '.properties.tags.IdleSince')
    # Busy while IMDS is down: nothing is written, but the idle start is gone
    add_session 2 user
    touch "${STUB_STATE}/fail-imds"
    run_reporter
    [ "$status" -ne 0 ]
    [ ! -e "${STATE}/idle-since" ]
    # Idle again: IdleSince starts over instead of reusing the old value
    rm -f "${STUB_STATE}/fail-imds" "${STUBS}"/loginctl.sessions
    sleep 1
    run_reporter
    [ "$status" -eq 0 ]
    [ "$(requests | tail -n 1 | jq -r '.properties.tags.IdleSince')" != "${first_since}" ]
}

@test "idle reporter: IMDS failure writes no tags" {
    touch "${STUB_STATE}/fail-imds"
    run_reporter
    [ "$status" -ne 0 ]
    [[ "$output" == *"IMDS"* ]]
    [ ! -s "${STUB_STATE}/requests.log" ]
    [ ! -e "${STATE}/idle-since" ]
}

@test "idle reporter: failing to clear IdleSince leaves the heartbeat stale" {
    run_reporter
    rm -f "${STUB_STATE}/requests.log"
    touch "${STUB_STATE}/fail-arm-delete"
    echo "ESTAB 0 0 10.0.0.4:22 192.0.2.10:50000" >"${STUBS}/ss.out"
    run_reporter
    [ "$status" -ne 0 ]
    run requests
    [ "${#lines[@]}" -eq 1 ]
    [ "$(jq -r '.operation' <<<"${lines[0]}")" = "Delete" ]
}

@test "idle reporter: failing ARM write keeps IdleSince state unset" {
    touch "${STUB_STATE}/fail-arm-merge"
    run_reporter
    [ "$status" -ne 0 ]
    [ ! -e "${STATE}/idle-since" ]
}

@test "idle reporter: unsynchronised clock writes no tags" {
    echo no >"${STUBS}/timedatectl.out"
    run_reporter
    [ "$status" -ne 0 ]
    [[ "$output" == *"Clock not synchronised"* ]]
    [ ! -s "${STUB_STATE}/requests.log" ]
}

@test "idle reporter: only ever touches IdleHeartbeat and IdleSince, never AutoStopIdleMinutes" {
    run_reporter
    add_session 2 user
    run_reporter
    run bash -c "jq -r '.body.properties.tags | keys[]' '${STUB_STATE}/requests.log' | sort -u"
    [ "$output" = "$(printf 'IdleHeartbeat\nIdleSince')" ]
    run grep -c AutoStopIdleMinutes "${REPORTER}"
    [ "$output" = "0" ]
}

@test "idle reporter: timestamps are UTC ISO 8601 and not ahead of the clock" {
    run_reporter
    local heartbeat
    heartbeat=$(requests | tail -n 1 | jq -r '.properties.tags.IdleHeartbeat')
    [[ "${heartbeat}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
    [ "$(date -u -d "${heartbeat}" +%s)" -le "$(date -u +%s)" ]
}

@test "idle reporter: reads the time only after the clock check" {
    # date prints a stale time until timedatectl (the clock check) has run,
    # as if NTP stepped the clock during the sync.
    cat >"${STUBS}/timedatectl" <<EOF
#!/usr/bin/env bash
touch "${STUBS}/clock-checked"
echo yes
EOF
    cat >"${STUBS}/date" <<EOF
#!/usr/bin/env bash
[ -e "${STUBS}/clock-checked" ] || { echo 2000-01-01T00:00:00Z; exit 0; }
exec "$(command -v date)" "\$@"
EOF
    chmod +x "${STUBS}/timedatectl" "${STUBS}/date"
    run_reporter
    [ "$status" -eq 0 ]
    run requests
    [[ "$output" != *"2000-01-01"* ]]
}

@test "idle reporter: sends the managed identity token only as a bearer header" {
    # curl stub: record every argument, then run the real curl.
    local real_curl
    real_curl=$(command -v curl)
    cat >"${STUBS}/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" >>"${STUBS}/curl.args"
exec "${real_curl}" "\$@"
EOF
    chmod +x "${STUBS}/curl"
    run_reporter
    [ "$status" -eq 0 ]
    run jq -r '.auth' "${STUB_STATE}/requests.log"
    [ "${lines[0]}" = "Bearer test-token" ]
    [ -s "${STUBS}/curl.args" ]
    run grep -F test-token "${STUBS}/curl.args"
    [ "$status" -eq 1 ]
}

@test "idle reporter: --clear only removes IdleSince and never fails" {
    run_reporter
    rm -f "${STUB_STATE}/requests.log"
    run env PATH="${STUBS}:${PATH}" bash "${REPORTER}" --clear
    [ "$status" -eq 0 ]
    [[ "$output" == *"Shutdown: cleared IdleSince"* ]]
    run requests
    [ "${#lines[@]}" -eq 1 ]
    [ "${lines[0]}" = '{"operation":"Delete","properties":{"tags":{"IdleSince":""}}}' ]
    [ ! -e "${STATE}/idle-since" ]

    touch "${STUB_STATE}/fail-imds"
    run env PATH="${STUBS}:${PATH}" bash "${REPORTER}" --clear
    [ "$status" -eq 0 ]
    [[ "$output" == *"IMDS unavailable"* ]]
    rm -f "${STUB_STATE}/fail-imds"
    touch "${STUB_STATE}/fail-arm-delete"
    run env PATH="${STUBS}:${PATH}" bash "${REPORTER}" --clear
    [ "$status" -eq 0 ]
    [[ "$output" == *"clearing IdleSince failed"* ]]
}

@test "idle reporter: the first write after boot clears IdleSince before the heartbeat" {
    for busy in no yes; do
        rm -rf "${STATE}" "${STUB_STATE}/requests.log" "${STUBS}"/loginctl.sessions
        [ "${busy}" = no ] || add_session 4 user
        run_reporter
        [ "$status" -eq 0 ]
        run requests
        [ "${lines[0]}" = '{"operation":"Delete","properties":{"tags":{"IdleSince":""}}}' ]
        [ "$(jq -r '.properties.tags | has("IdleHeartbeat")' <<<"${lines[1]}")" = "true" ]
    done
}

@test "idle reporter role: opt-in, root timer and IMDS limited to root" {
    local role="${REPO_ROOT}/ansible/roles/azure_idle_reporter"
    run grep -A1 "role: azure_idle_reporter" "${REPO_ROOT}/ansible/playbooks/main.yml"
    [[ "$output" == *"'azure_idle_reporter' in server_features"* ]]
    run grep "^OnUnitActiveSec=" "${role}/templates/azure-idle-reporter.timer.j2"
    [ "$status" -eq 0 ]
    run grep -E '^(User|DynamicUser)=' "${role}/templates/azure-idle-reporter.service.j2"
    [ "$status" -eq 1 ]
    run grep -F 'Environment=AZURE_IDLE_REPORTER_CONFIG={{ azure_idle_reporter_config }}' "${role}/templates/azure-idle-reporter.service.j2"
    [ "$status" -eq 0 ]
    run grep -F -- "-d 169.254.169.254/32 -m owner ! --uid-owner 0 -j REJECT" "${role}/tasks/main.yml"
    [ "$status" -eq 0 ]
    run grep '^azure_idle_reporter_interval: "5min"' "${role}/defaults/main.yml"
    [ "$status" -eq 0 ]
    local shutdown="${role}/templates/azure-idle-reporter-shutdown.service.j2"
    run grep -F 'ExecStop={{ azure_idle_reporter_script }} --clear' "${shutdown}"
    [ "$status" -eq 0 ]
    run grep -E '^TimeoutStopSec=[0-9]+s$' "${shutdown}"
    [ "$status" -eq 0 ]
    # Stopped after the reporter, so no report runs after the clear. Not
    # ordered against the timer, which risks a boot ordering cycle.
    run grep -Fx 'Before=azure-idle-reporter.service' "${shutdown}"
    [ "$status" -eq 0 ]
}
