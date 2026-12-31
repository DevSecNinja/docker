#!/usr/bin/env bats
# Tests for Docker provisioning

# Setup function runs before each test
setup() {
	# Get repository root
	REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
	export REPO_ROOT
	ANSIBLE_DIR="${REPO_ROOT}/ansible"
	export ANSIBLE_DIR
}

@test "docker-test: ansible is available" {
	if ! command -v ansible >/dev/null 2>&1; then
		run pip install ansible
		[ "$status" -eq 0 ]
	fi
	run ansible --version
	[ "$status" -eq 0 ]
}

@test "docker-test: ansible collections can be installed" {
	run ansible-galaxy collection install community.general ansible.posix community.docker
	[ "$status" -eq 0 ]
}

@test "docker-test: required roles can be installed" {
	cd "$ANSIBLE_DIR"
	run ansible-galaxy role install -r requirements.yml
	if [ "${status}" -ne 0 ]; then
		echo "ansible-galaxy role install failed (exit ${status}):" >&2
		echo "${output}" >&2
	fi
	[ "${status}" -eq 0 ]

	# The playbook tests need the pinned version on the roles path, so check it
	# is actually there rather than trusting the install exit code alone.
	expected_version=$(awk '/name: geerlingguy\.docker/ { found = 1 } found && /version:/ { print $2; exit }' requirements.yml)
	[ -n "${expected_version}" ]
	run ansible-galaxy role list geerlingguy.docker
	if [[ "${output}" != *"- geerlingguy.docker, ${expected_version}"* ]]; then
		echo "geerlingguy.docker ${expected_version} is not installed:" >&2
		echo "${output}" >&2
	fi
	[[ "${output}" == *"- geerlingguy.docker, ${expected_version}"* ]]
}

@test "docker-test: can create test inventory" {
	mkdir -p /tmp/test-inventory
	cat > /tmp/test-inventory/hosts.yml <<'EEOF'
---
all:
  children:
    application_servers:
      hosts:
        localhost:
          ansible_connection: local
          ansible_become: true
          server_features:
            - docker
            - chezmoi
          compose_modules: []
EEOF

	[ -f /tmp/test-inventory/hosts.yml ]
}

@test "docker-test: playbook passes check mode" {
	if [ "$CI" != "true" ]; then
		skip "Skipping Docker installation test in local environment (can cause system hangs)"
	fi

	# Ensure ansible is installed
	if ! command -v ansible-playbook >/dev/null 2>&1; then
		pip install ansible
	fi

	# Install collections
	ansible-galaxy collection install community.general ansible.posix community.docker

	# Create test inventory
	mkdir -p /tmp/test-inventory
	cat > /tmp/test-inventory/hosts.yml <<'EEOF'
---
all:
  children:
    application_servers:
      hosts:
        localhost:
          ansible_connection: local
          ansible_become: true
          server_features:
            - docker
            - chezmoi
          compose_modules: []
EEOF

	cd "$REPO_ROOT"
	run ansible-playbook \
		--check \
		--inventory /tmp/test-inventory/hosts.yml \
		--extra-vars "target_host=localhost" \
		--skip-tags traefik \
		ansible/playbooks/main.yml

	# Print output on failure to aid CI debugging
	if [ "$status" -ne 0 ] && ! [[ "$output" =~ "check mode is not supported" ]]; then
		echo "ansible-playbook check failed (exit $status):" >&2
		echo "$output" >&2
	fi

	# Accept success (0) or check-mode specific warnings
	[ "$status" -eq 0 ] || [[ "$output" =~ "check mode is not supported" ]]
}

@test "docker-test: docker role can be applied" {
	if [ "$CI" != "true" ]; then
		skip "Skipping Docker installation test in local environment (can cause system hangs)"
	fi

	# Ensure ansible is installed
	if ! command -v ansible-playbook >/dev/null 2>&1; then
		pip install ansible
	fi

	# Install collections
	ansible-galaxy collection install community.general ansible.posix community.docker

	# Create test inventory
	# CI runners (ubuntu-24.04) have Docker pre-installed. The geerlingguy.docker
	# role's apt update handler skips when run with --tags, leaving the apt cache
	# stale after adding the docker-ce repo. Work around this by skipping package
	# installation (docker_packages: [], docker_install_compose_plugin: false)
	# and repo setup (docker_add_repo: false) since Docker is already present.
	mkdir -p /tmp/test-inventory
	cat > /tmp/test-inventory/hosts.yml <<'EEOF'
---
all:
  children:
    application_servers:
      hosts:
        localhost:
          ansible_connection: local
          ansible_become: true
          server_features:
            - docker
          compose_modules: []
          docker_packages: []
          docker_install_compose_plugin: false
          docker_add_repo: false
    docker_servers:
      children:
        application_servers:
EEOF

	cd "$REPO_ROOT"
	run ansible-playbook \
		--inventory /tmp/test-inventory/hosts.yml \
		--extra-vars "target_host=localhost" \
		--tags docker \
		--skip-tags docker_group \
		ansible/playbooks/main.yml

	# Print output on failure to aid CI debugging
	if [ "$status" -ne 0 ]; then
		echo "ansible-playbook failed (exit $status):" >&2
		echo "$output" >&2
	fi

	# Check if docker was installed successfully
	[ "$status" -eq 0 ]
}

@test "docker-test: docker command is available after installation" {
	# This test checks if docker was installed by the previous test
	if command -v docker >/dev/null 2>&1; then
		run docker --version
		[ "$status" -eq 0 ]
	else
		skip "Docker not installed (requires previous test to run successfully)"
	fi
}

@test "docker-test: docker service is running" {
	# Check if docker service is running
	if ! command -v docker >/dev/null 2>&1; then
		skip "Docker command not available (requires previous tests to install Docker)"
	fi

	if ! command -v systemctl >/dev/null 2>&1; then
		skip "systemctl not available (systemd not managing services)"
	fi

	run sudo systemctl is-active docker

	# Pass if the service is reported as active
	if [ "$status" -eq 0 ] && [[ "$output" == "active" ]]; then
		return 0
	fi

	# If systemctl indicates systemd is not managing services, skip
	if [[ "$output" =~ "System has not been booted with systemd" ]] || \
	   [[ "$output" =~ "Failed to connect to bus" ]] || \
	   [[ "$output" =~ "could not be found" ]] || \
	   [[ "$output" =~ "not-found" ]]; then
		skip "Docker service not managed by systemd: ${output}"
	fi

	# At this point, Docker and systemd are available and the service exists but is not active
	echo "Expected 'docker' service to be active under systemd, but 'systemctl is-active docker' returned status ${status} with output: ${output}" >&2
	[ "$status" -eq 0 ]
}
