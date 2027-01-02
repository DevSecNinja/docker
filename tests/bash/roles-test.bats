#!/usr/bin/env bats
# Test file for additional Ansible roles
# Tests for system_setup, ufw, maintenance, and docker_group roles

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    export REPO_ROOT
    ANSIBLE_DIR="${REPO_ROOT}/ansible"
    export ANSIBLE_DIR
}

# ============================================================
# system_setup role tests
# ============================================================

@test "system_setup role: directory structure exists" {
    [ -d "${ANSIBLE_DIR}/roles/system_setup/tasks" ]
    [ -d "${ANSIBLE_DIR}/roles/system_setup/defaults" ]
    [ -d "${ANSIBLE_DIR}/roles/system_setup/meta" ]
    [ -d "${ANSIBLE_DIR}/roles/system_setup/templates" ]
}

@test "system_setup role: main.yml exists and has valid syntax" {
    [ -f "${ANSIBLE_DIR}/roles/system_setup/tasks/main.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/system_setup/tasks/main.yml"
    [ "$status" -eq 0 ]
}

@test "system_setup role: uses FQCN for ansible.builtin modules" {
    # Check for bare module names at the start of a task (after - name:)
    # Exclude attribute names like 'shell:' within other modules
    run grep -E "^- (user|group|file|template|copy|command|shell|apt|debug):" \
        "${ANSIBLE_DIR}/roles/system_setup/tasks/main.yml"
    # Should find nothing (all should use FQCN)
    [ "$status" -eq 1 ] || [ -z "$output" ]
}

@test "system_setup role: defaults exist" {
    [ -f "${ANSIBLE_DIR}/roles/system_setup/defaults/main.yml" ]
}

# ============================================================
# docker_group role tests
# ============================================================

@test "docker_group role: directory structure exists" {
    [ -d "${ANSIBLE_DIR}/roles/docker_group/tasks" ]
    [ -d "${ANSIBLE_DIR}/roles/docker_group/defaults" ]
    [ -d "${ANSIBLE_DIR}/roles/docker_group/meta" ]
}

@test "docker_group role: main.yml exists and has valid syntax" {
    [ -f "${ANSIBLE_DIR}/roles/docker_group/tasks/main.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/docker_group/tasks/main.yml"
    [ "$status" -eq 0 ]
}

@test "docker_group role: uses FQCN for ansible.builtin modules" {
    run grep -E "^\s+(group|user|file|debug):" \
        "${ANSIBLE_DIR}/roles/docker_group/tasks/main.yml"
    # Should find nothing (all should use FQCN)
    [ "$status" -eq 1 ] || [ -z "$output" ]
}

@test "docker_group role: has README documentation" {
    [ -f "${ANSIBLE_DIR}/roles/docker_group/README.md" ]
}

# ============================================================
# ufw role tests
# ============================================================

@test "ufw role: directory structure exists" {
    [ -d "${ANSIBLE_DIR}/roles/ufw/tasks" ]
    [ -d "${ANSIBLE_DIR}/roles/ufw/defaults" ]
    [ -d "${ANSIBLE_DIR}/roles/ufw/meta" ]
}

@test "ufw role: main.yml exists and has valid syntax" {
    [ -f "${ANSIBLE_DIR}/roles/ufw/tasks/main.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/ufw/tasks/main.yml"
    [ "$status" -eq 0 ]
}

@test "ufw role: uses FQCN for ansible.builtin modules" {
    run grep -E "^\s+(apt|command|debug):" "${ANSIBLE_DIR}/roles/ufw/tasks/main.yml"
    # Should find nothing (all should use FQCN)
    [ "$status" -eq 1 ] || [ -z "$output" ]
}

@test "ufw role: uses community.general.ufw module" {
    run grep "community.general.ufw" "${ANSIBLE_DIR}/roles/ufw/tasks/main.yml"
    [ "$status" -eq 0 ]
}

@test "ufw role: defaults include SSH protection" {
    run grep -E "ufw_allow_ssh|ufw_ssh_port" "${ANSIBLE_DIR}/roles/ufw/defaults/main.yml"
    [ "$status" -eq 0 ]
}

# ============================================================
# maintenance role tests
# ============================================================

@test "maintenance role: directory structure exists" {
    [ -d "${ANSIBLE_DIR}/roles/maintenance/tasks" ]
    [ -d "${ANSIBLE_DIR}/roles/maintenance/defaults" ]
    [ -d "${ANSIBLE_DIR}/roles/maintenance/meta" ]
    [ -d "${ANSIBLE_DIR}/roles/maintenance/templates" ]
    [ -d "${ANSIBLE_DIR}/roles/maintenance/handlers" ]
}

@test "maintenance role: main.yml exists and has valid syntax" {
    [ -f "${ANSIBLE_DIR}/roles/maintenance/tasks/main.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/maintenance/tasks/main.yml"
    [ "$status" -eq 0 ]
}

@test "maintenance role: daily maintenance tasks exist and valid" {
    [ -f "${ANSIBLE_DIR}/roles/maintenance/tasks/setup_daily_maintenance.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/maintenance/tasks/setup_daily_maintenance.yml"
    [ "$status" -eq 0 ]
}

@test "maintenance role: weekly maintenance tasks exist and valid" {
    [ -f "${ANSIBLE_DIR}/roles/maintenance/tasks/setup_weekly_maintenance.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/maintenance/tasks/setup_weekly_maintenance.yml"
    [ "$status" -eq 0 ]
}

@test "maintenance role: user tools maintenance tasks exist and valid" {
    [ -f "${ANSIBLE_DIR}/roles/maintenance/tasks/user_tools_maintenance.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/maintenance/tasks/user_tools_maintenance.yml"
    [ "$status" -eq 0 ]
}

@test "maintenance role: uses FQCN for ansible.builtin modules" {
    # Check all maintenance task files
    # Any module listed here must be referenced as ansible.builtin.<module>.
    # Keep both systemd names so deprecated systemd and current systemd_service
    # shorthand are rejected.
    local disallowed_modules="apt|command|cron|debug|file|getent|include_tasks|meta|set_fact|stat|systemd_service|systemd|template"
    for file in main.yml setup_daily_maintenance.yml setup_weekly_maintenance.yml setup_docker_maintenance.yml setup_dccd_deploy.yml docker_maintenance.yml user_tools_maintenance.yml; do
        run grep -E "^\s+(${disallowed_modules}):" \
            "${ANSIBLE_DIR}/roles/maintenance/tasks/${file}"
        # Should find nothing (all should use FQCN)
        [ "$status" -eq 1 ] || [ -z "$output" ]
    done
}

@test "maintenance role: systemd templates exist" {
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/maintenance-daily.service.j2" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/maintenance-daily.timer.j2" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/maintenance-weekly.service.j2" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/maintenance-weekly.timer.j2" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/maintenance-docker.service.j2" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/maintenance-docker.timer.j2" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/dccd-deploy.service.j2" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/dccd-deploy.timer.j2" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/dccd-commit-check.service.j2" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/templates/dccd-commit-check.timer.j2" ]
}

@test "maintenance role: dccd quiet commit check uses extra hourly systemd timer" {
    local dccd_tasks="${ANSIBLE_DIR}/roles/maintenance/tasks/setup_dccd_deploy.yml"
    local dccd_defaults="${ANSIBLE_DIR}/roles/maintenance/defaults/main.yml"
    local dccd_quiet_service="${ANSIBLE_DIR}/roles/maintenance/templates/dccd-commit-check.service.j2"
    local dccd_quiet_timer="${ANSIBLE_DIR}/roles/maintenance/templates/dccd-commit-check.timer.j2"

    [ -f "$dccd_tasks" ]
    [ -f "$dccd_quiet_service" ]
    [ -f "$dccd_quiet_timer" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "$dccd_tasks"
    [ "$status" -eq 0 ]

    run grep -F 'maintenance_dccd_schedule: "*-*-* 00:00:00"' "$dccd_defaults"
    [ "$status" -eq 0 ]
    run grep -F 'maintenance_dccd_quiet_schedule: "*-*-* *:00:00"' "$dccd_defaults"
    [ "$status" -eq 0 ]
    run grep -F "src: dccd-deploy.timer.j2" "$dccd_tasks"
    [ "$status" -eq 0 ]
    run grep -F "src: dccd-commit-check.timer.j2" "$dccd_tasks"
    [ "$status" -eq 0 ]
    run grep -F "OnCalendar={{ maintenance_dccd_quiet_schedule }}" "$dccd_quiet_timer"
    [ "$status" -eq 0 ]
    run grep -F -- "-q" "$dccd_quiet_service"
    [ "$status" -eq 0 ]
}

@test "maintenance role: docker maintenance tasks exist" {
    [ -f "${ANSIBLE_DIR}/roles/maintenance/tasks/docker_maintenance.yml" ]
    [ -f "${ANSIBLE_DIR}/roles/maintenance/tasks/setup_docker_maintenance.yml" ]
}

@test "maintenance role: docker maintenance playbook exists and has valid syntax" {
    [ -f "${REPO_ROOT}/ansible/playbooks/maintenance-docker.yml" ]
    run ansible-playbook "${REPO_ROOT}/ansible/playbooks/maintenance-docker.yml" --syntax-check
    [ "$status" -eq 0 ]
}

# ============================================================
# package_managers role tests
# ============================================================

@test "package_managers role: directory structure exists" {
    [ -d "${ANSIBLE_DIR}/roles/package_managers/tasks" ]
    [ -d "${ANSIBLE_DIR}/roles/package_managers/defaults" ]
    [ -d "${ANSIBLE_DIR}/roles/package_managers/meta" ]
}

@test "package_managers role: main.yml exists and has valid syntax" {
    [ -f "${ANSIBLE_DIR}/roles/package_managers/tasks/main.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/package_managers/tasks/main.yml"
    [ "$status" -eq 0 ]
}

@test "package_managers role: install_homebrew.yml exists and has valid syntax" {
    [ -f "${ANSIBLE_DIR}/roles/package_managers/tasks/install_homebrew.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/package_managers/tasks/install_homebrew.yml"
    [ "$status" -eq 0 ]
}

@test "package_managers role: uses FQCN for ansible.builtin modules" {
    for file in main.yml install_homebrew.yml; do
        run grep -E "^\s+(apt|command|copy|debug|file|get_url|stat|include_tasks):" \
            "${ANSIBLE_DIR}/roles/package_managers/tasks/${file}"
        # Should find nothing (all should use FQCN)
        [ "$status" -eq 1 ] || [ -z "$output" ]
    done
}

@test "package_managers role: defaults exist" {
    [ -f "${ANSIBLE_DIR}/roles/package_managers/defaults/main.yml" ]
}

@test "package_managers role: cleans up temporary sudo in always block" {
    run grep -A2 "always:" "${ANSIBLE_DIR}/roles/package_managers/tasks/install_homebrew.yml"
    [ "$status" -eq 0 ]
    run grep "homebrew_temp_" "${ANSIBLE_DIR}/roles/package_managers/tasks/install_homebrew.yml"
    [ "$status" -eq 0 ]
}

@test "package_managers role: is included in main playbook" {
    run grep "role: package_managers" "${ANSIBLE_DIR}/playbooks/main.yml"
    [ "$status" -eq 0 ]
}

# ============================================================
# docker_compose_modules role tests
# ============================================================

@test "docker_compose_modules role: uses FQCN for ansible.builtin modules" {
    # Check for bare module names at task level (starting with hyphen)
    # Exclude attribute names like 'file:' within other modules
    for file in main.yml deploy_module.yml; do
        run grep -E "^- (file|template|debug|include_tasks|include_vars):" \
            "${ANSIBLE_DIR}/roles/docker_compose_modules/tasks/${file}"
        # Should find nothing (all should use FQCN)
        [ "$status" -eq 1 ] || [ -z "$output" ]
    done
}

@test "docker_compose_modules role: traefik module configuration exists" {
    [ -f "${ANSIBLE_DIR}/roles/docker_compose_modules/vars/modules/traefik.yml" ]
    run yamllint -c "${REPO_ROOT}/.yamllint" "${ANSIBLE_DIR}/roles/docker_compose_modules/vars/modules/traefik.yml"
    [ "$status" -eq 0 ]
}

# ============================================================
# Removed traefik role verification (duplicate was removed)
# ============================================================

@test "duplicate traefik role: should not exist (using docker_compose_modules instead)" {
    [ ! -d "${ANSIBLE_DIR}/roles/traefik" ]
}

# ============================================================
# orca_server role tests
# ============================================================

@test "orca_server role: directory structure exists and is included in main playbook" {
    for dir in tasks defaults meta handlers templates files; do
        [ -d "${ANSIBLE_DIR}/roles/orca_server/${dir}" ]
    done
    [ -f "${ANSIBLE_DIR}/roles/orca_server/README.md" ]
    run grep -A1 "role: orca_server" "${ANSIBLE_DIR}/playbooks/main.yml"
    [ "$status" -eq 0 ]
    [[ "$output" == *"'orca_server' in server_features"* ]]
}

@test "orca_server role: task files pass yamllint and use FQCN modules" {
    for file in "${ANSIBLE_DIR}"/roles/orca_server/{tasks,handlers,defaults,meta}/*.yml; do
        run yamllint -c "${REPO_ROOT}/.yamllint" "$file"
        [ "$status" -eq 0 ]
        # A bare module name is a key with no value on its line (its arguments
        # follow), unlike module parameters such as "user: orca".
        run grep -E "^\s*-?\s*(apt|command|copy|file|template|user|systemd|systemd_service|get_url|unarchive|slurp|lineinfile|blockinfile|wait_for|assert|debug|set_fact|include_role|import_tasks|deb822_repository|modprobe|tempfile|uri|authorized_key):\s*$" "$file"
        [ "$status" -eq 1 ]
    done
}

@test "orca_server role: release is pinned per architecture with a SHA-256" {
    local defaults="${ANSIBLE_DIR}/roles/orca_server/defaults/main.yml"
    run grep -cE '^\s+# renovate: datasource=github-release-attachments depName=stablyai/orca$' "$defaults"
    [ "$output" = "2" ]
    run grep -cE '^\s+version: "v[0-9]+\.[0-9]+\.[0-9]+"$' "$defaults"
    [ "$output" = "2" ]
    run grep -cE '^\s+sha256: "[a-f0-9]{64}"$' "$defaults"
    [ "$output" = "2" ]
    # Both architectures pin the same release
    run bash -c "grep -E '^\s+version: ' '$defaults' | sort -u | wc -l"
    [ "$output" = "1" ]
}

@test "orca_server role: Renovate tracks the release, soaks it and never automerges" {
    local config="${REPO_ROOT}/renovate.json5"
    run grep -F 'ansible/roles/orca_server/defaults/main\\.yml$' "$config"
    [ "$status" -eq 0 ]
    run grep -F 'datasourceTemplate: "github-release-attachments"' "$config"
    [ "$status" -eq 0 ]
    run grep -A8 'matchPackageNames: \["stablyai/orca"\]' "$config"
    [[ "$output" == *'minimumReleaseAge: "14 days"'* ]]
    [[ "$output" == *"automerge: false"* ]]
}

@test "orca_server role: server binds to loopback without remote self-update" {
    local unit="${ANSIBLE_DIR}/roles/orca_server/templates/orca-server.service.j2"
    run grep "^ExecStart=" "$unit"
    [ "$status" -eq 0 ]
    [[ "$output" == *"--bind {{ orca_server_bind }}"* ]]
    [[ "$output" == *"--refuse-public"* ]]
    [[ "$output" == *"--no-pairing"* ]]
    [[ "$output" != *"--supervise"* ]]
    run grep '^orca_server_bind: "127.0.0.1"' "${ANSIBLE_DIR}/roles/orca_server/defaults/main.yml"
    [ "$status" -eq 0 ]
}

@test "orca_server role: account gets no sudo or docker group and rootful Docker is masked" {
    local tasks_dir="${ANSIBLE_DIR}/roles/orca_server/tasks"
    run grep -rE "groups:|sudoers" "$tasks_dir"
    [ "$status" -eq 1 ]
    run grep -A6 "Stop and mask the rootful Docker units" "${tasks_dir}/docker_rootless.yml"
    [[ "$output" == *"masked: true"* ]]
    run grep -A3 "^orca_server_rootful_docker_units:" "${ANSIBLE_DIR}/roles/orca_server/defaults/main.yml"
    [[ "$output" == *"docker.service"* ]]
    [[ "$output" == *"docker.socket"* ]]
}

# ============================================================
# Inventory structure tests
# ============================================================

@test "inventory: hosts.yml uses server type groups instead of docker_servers" {
    # docker_servers must not directly contain hosts (it should only be a parent group)
    run bash -c "awk '/docker_servers:/,/^[^ ]/' ${ANSIBLE_DIR}/inventory/hosts.yml | grep -E '^\s+hosts:'"
    [ "$status" -eq 1 ]

    # Server type groups must exist
    run grep "application_servers" "${ANSIBLE_DIR}/inventory/hosts.yml"
    [ "$status" -eq 0 ]
    run grep "development_servers" "${ANSIBLE_DIR}/inventory/hosts.yml"
    [ "$status" -eq 0 ]
    # dmz_servers removed (svlazextpub decommissioned)
}

@test "inventory: each host belongs to exactly one server type group" {
    # Ensure ansible is installed
    if ! command -v ansible-inventory >/dev/null 2>&1; then
        pip install ansible >/dev/null 2>&1
    fi

    # Define server type groups
    local server_type_groups="application_servers development_servers infrastructure_servers agent_servers"

    # Get all hosts from the inventory
    cd "$REPO_ROOT"
    local hosts
    hosts=$(ansible-inventory -i "${ANSIBLE_DIR}/inventory/hosts.yml" --list 2>/dev/null \
        | python3 -c "import sys,json; d=json.load(sys.stdin); meta=d.get('_meta',{}).get('hostvars',{}); print(' '.join(meta.keys()))")

    for host in $hosts; do
        local count=0
        for group in $server_type_groups; do
            # Check if this host is in this group
            local in_group
            in_group=$(ansible-inventory -i "${ANSIBLE_DIR}/inventory/hosts.yml" --list 2>/dev/null \
                | python3 -c "import sys,json; d=json.load(sys.stdin); g=d.get('${group}',{}).get('hosts',[]); print('yes' if '${host}' in g else 'no')")
            if [ "$in_group" = "yes" ]; then
                count=$((count + 1))
            fi
        done
        # Each host must be in exactly one server type group
        [ "$count" -eq 1 ] || {
            echo "Host '${host}' is in ${count} server type groups (expected exactly 1)" >&2
            false
        }
    done
}

@test "inventory: ansible_host is defined for every host" {
    # Ensure ansible is installed
    if ! command -v ansible-inventory >/dev/null 2>&1; then
        pip install ansible >/dev/null 2>&1
    fi

    cd "$REPO_ROOT"
    # Get hostvars and check ansible_host for each
    local result
    result=$(ansible-inventory -i "${ANSIBLE_DIR}/inventory/hosts.yml" --list 2>/dev/null \
        | python3 -c "
import sys, json
d = json.load(sys.stdin)
hostvars = d.get('_meta', {}).get('hostvars', {})
missing = [h for h, v in hostvars.items() if 'ansible_host' not in v]
if missing:
    print('MISSING: ' + ', '.join(missing))
    sys.exit(1)
else:
    print('OK')
")
    [ "$result" = "OK" ] || {
        echo "Hosts missing ansible_host: ${result}" >&2
        false
    }
}

@test "inventory: no server_type variable in host_vars (DD-37)" {
    # server_type must be derived from group membership, not set explicitly
    for host_var_file in "${ANSIBLE_DIR}"/inventory/host_vars/*.yml; do
        run grep -E "^server_type:" "$host_var_file"
        [ "$status" -eq 1 ] || {
            echo "Found explicit server_type in $(basename "$host_var_file") — must be derived from group_names (DD-37)" >&2
            false
        }
    done
}

@test "inventory: svlazext has server_environment set to production" {
    run grep "server_environment: production" "${ANSIBLE_DIR}/inventory/host_vars/svlazext.yml"
    [ "$status" -eq 0 ]
}

@test "inventory: svldev has server_environment set to development" {
    run grep "server_environment: development" "${ANSIBLE_DIR}/inventory/host_vars/svldev.yml"
    [ "$status" -eq 0 ]
}

@test "inventory: svlazorca is an isolated agent server" {
    if ! command -v ansible-inventory >/dev/null 2>&1; then
        pip install ansible >/dev/null 2>&1
    fi
    # svlazorca is a direct member of agent_servers and of no other server type group
    cd "$REPO_ROOT"
    run bash -c "ansible-inventory -i '${ANSIBLE_DIR}/inventory/hosts.yml' --list 2>/dev/null \
        | python3 -c 'import json, sys; d = json.load(sys.stdin); print(\" \".join(sorted(g for g in (\"agent_servers\", \"application_servers\", \"development_servers\", \"infrastructure_servers\") if \"svlazorca\" in d.get(g, {}).get(\"hosts\", []))))'"
    [ "$status" -eq 0 ]
    [ "$output" = "agent_servers" ]

    local host_vars="${ANSIBLE_DIR}/inventory/host_vars/svlazorca.yml"
    # No other repositories, no rootful Docker
    run grep -E "^\s+- (git_repos|docker|devcontainer_prebuild)$" "$host_vars"
    [ "$status" -eq 1 ]
    # Internet-facing: key-only SSH and nothing but SSH through UFW
    run grep "^sshd_hardening_enabled: true" "$host_vars"
    [ "$status" -eq 0 ]
    run grep "^ufw_allowed_ports: \[\]" "$host_vars"
    [ "$status" -eq 0 ]
}

@test "system_setup role: SSH hardening is opt-in and key-only" {
    run grep "^sshd_hardening_enabled: false" "${ANSIBLE_DIR}/roles/system_setup/defaults/main.yml"
    [ "$status" -eq 0 ]
    local template="${ANSIBLE_DIR}/roles/system_setup/templates/sshd-hardening.conf.j2"
    run grep -x "PasswordAuthentication no" "$template"
    [ "$status" -eq 0 ]
    run grep -x "KbdInteractiveAuthentication no" "$template"
    [ "$status" -eq 0 ]
    run grep -x "PermitRootLogin no" "$template"
    [ "$status" -eq 0 ]
}

@test "inventory: Homebrew owner matches interactive user" {
    for host_vars in "${ANSIBLE_DIR}"/inventory/host_vars/*.yml; do
        if grep -q "^chezmoi_user:" "$host_vars"; then
            local chezmoi_user
            local homebrew_user
            chezmoi_user="$(grep "^chezmoi_user:" "$host_vars" | awk '{print $2}')"
            homebrew_user="$(grep "^homebrew_user:" "$host_vars" | awk '{print $2}')"

            [ -n "$homebrew_user" ]
            [ "$homebrew_user" = "$chezmoi_user" ]
        fi
    done
}
