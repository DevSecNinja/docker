#!/usr/bin/env bash
# Converges the orca_server role in a disposable Debian 13 systemd container
# and checks the result: a first run, an idempotence run and a check run.
#
#   tests/orca-server/run.sh            # uses docker, or podman when docker is absent
#   CONTAINER_ENGINE=podman tests/orca-server/run.sh
#   KEEP_CONTAINER=1 tests/orca-server/run.sh
#   SKIP_BUILD=1 tests/orca-server/run.sh   # reuse an existing image
#
# The container runs privileged with systemd as PID 1, because the role needs
# a systemd user manager and user namespaces. Only use it on a disposable host
# or CI runner.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
engine=${CONTAINER_ENGINE:-$(command -v docker >/dev/null 2>&1 && echo docker || echo podman)}
name=${ORCA_TEST_CONTAINER:-orca-server-role-test}
image="localhost/${name}:latest"
home_volume="${name}-home"
# Path of the repository as the container engine sees it (differs on Windows).
source_dir=${ORCA_TEST_SOURCE:-${repo_root}}

cleanup() {
    if [ "${KEEP_CONTAINER:-0}" != "1" ]; then
        "${engine}" rm -f "${name}" >/dev/null 2>&1 || true
        "${engine}" volume rm -f "${home_volume}" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

if [ "${SKIP_BUILD:-0}" != "1" ]; then
    "${engine}" build --tag "${image}" --file "${repo_root}/tests/orca-server/Containerfile" "${repo_root}/tests/orca-server"
fi

cleanup
run_args=(--detach --privileged --name "${name}" --hostname orcatest)
if [ "${engine}" = "podman" ]; then
    run_args+=(--systemd=always)
else
    run_args+=(--cgroupns=private --tmpfs /run --tmpfs /run/lock)
fi
# Rootless Docker cannot put overlayfs on the container's own overlay root, so
# home directories live on a volume.
"${engine}" run "${run_args[@]}" \
    --volume "${home_volume}:/home" \
    --volume "${source_dir}:/src:ro" \
    "${image}" >/dev/null

echo "Waiting for systemd in the test container"
for _ in $(seq 1 30); do
    state=$("${engine}" exec "${name}" systemctl is-system-running 2>/dev/null || true)
    case ${state} in
    running | degraded) break ;;
    *) ;;
    esac
    sleep 2
done

echo "=== First run"
"${engine}" exec "${name}" bash /src/tests/orca-server/converge.sh

echo "=== Verify"
"${engine}" exec "${name}" bash /src/tests/orca-server/verify.sh

echo "=== Idempotence run"
output=$("${engine}" exec "${name}" bash /src/tests/orca-server/converge.sh)
recap=$(echo "${output}" | grep -A1 "PLAY RECAP" | tail -n 1)
echo "${recap}"
if ! echo "${recap}" | grep -q "changed=0 "; then
    echo "${output}" | grep -B4 "^changed:" >&2 || true
    echo "FAIL: the second run changed something" >&2
    exit 1
fi

echo "=== Check run"
"${engine}" exec "${name}" bash /src/tests/orca-server/converge.sh --check

echo "orca_server role test passed"
