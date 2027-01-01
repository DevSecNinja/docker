#!/usr/bin/env bash
# Checks the converged test container. Runs inside it as root.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

user=orca
uid=$(id -u "${user}")
as_user() {
    sudo -iu "${user}" bash -c "$1"
}
user_systemctl() {
    sudo -u "${user}" XDG_RUNTIME_DIR="/run/user/${uid}" systemctl --user "$@"
}

echo "--- account: no sudo, no docker group"
groups=$(id -nG "${user}")
[ "${groups}" = "${user}" ] || fail "unexpected groups: ${groups}"
if grep -q "may run" <<<"$(sudo -l -U "${user}")"; then
    fail "${user} has sudo rights"
fi

echo "--- rootful Docker is masked and stopped"
for unit in docker.socket docker.service containerd.service; do
    state=$(systemctl is-enabled "${unit}" 2>/dev/null || true)
    [ "${state}" = "masked" ] || fail "${unit} is ${state}, expected masked"
done
[ ! -S /var/run/docker.sock ] || fail "the rootful Docker socket exists"

echo "--- user services are running"
user_systemctl is-active --quiet docker.service || fail "rootless Docker is not running"
user_systemctl is-active --quiet orca-server.service || fail "orca-server is not running"

echo "--- Orca listens on loopback only"
listeners=$(ss -Hltn "sport = :6768")
echo "${listeners}"
grep -q "127.0.0.1:6768" <<<"${listeners}" || fail "nothing listens on 127.0.0.1:6768"
if grep -vq "127.0.0.1:6768" <<<"${listeners}"; then
    fail "port 6768 listens beyond loopback"
fi

echo "--- the service runs the pinned release without remote updates"
unit=$(grep "^ExecStart=" "/home/${user}/.config/systemd/user/orca-server.service")
grep -q -- "--bind 127.0.0.1" <<<"${unit}" || fail "missing --bind 127.0.0.1"
grep -q -- "--refuse-public" <<<"${unit}" || fail "missing --refuse-public"
if grep -q -- "--supervise" <<<"${unit}"; then
    fail "the service must not use --supervise"
fi
[ "$(stat -c %U /opt/orca-server/bin/orca-ide)" = "root" ] || fail "the server files are not root-owned"

echo "--- extra environment reaches the service unchanged"
grep -qF 'ORCA_TEST_VALUE=two words 100%' <<<"$(user_systemctl show orca-server.service --property=Environment)" ||
    fail "orca_server_extra_env was not passed through unchanged"

echo "--- rootless Docker works for the account"
grep -q "name=rootless" <<<"$(as_user 'docker info --format "{{.SecurityOptions}}"')" || fail "Docker is not rootless"
grep -q "Hello from Docker" <<<"$(as_user 'docker run --rm docker.io/library/hello-world')" || fail "docker run failed"
as_user 'docker compose version'

echo "--- agent tools"
as_user 'git --version && gh --version | head -n 1 && copilot --version | head -n 1 && orca-ide --version'

echo "--- pairing works from the account's shell"
as_user 'orca-ide pair --address 127.0.0.1 --json >/dev/null' || fail "orca-ide pair failed"

echo "All orca_server checks passed"
