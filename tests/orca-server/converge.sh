#!/usr/bin/env bash
# Runs the main playbook inside the test container. Extra arguments are passed
# to ansible-playbook (for example --check).
set -euo pipefail

rm -rf /work
cp -a /src /work
cd /work

export ANSIBLE_CONFIG=/work/ansible.cfg
export ANSIBLE_FORCE_COLOR=0
export PYTHONWARNINGS=ignore

# Kernels with nf_tables built in (WSL) list it in neither /proc/modules nor
# the container's empty /lib/modules. Record it as built in so modprobe and
# Docker's rootless setup tool see it, as they would on a VM.
if ! grep -q '^nf_tables ' /proc/modules; then
    modules_dir="/lib/modules/$(uname -r)"
    mkdir -p "${modules_dir}"
    echo "kernel/net/netfilter/nf_tables.ko" >"${modules_dir}/modules.builtin"
    touch "${modules_dir}/modules.dep" "${modules_dir}/modules.builtin.modinfo"
fi

# The ansible package bundles the collections; the playbook also lists
# geerlingguy.docker, which comes from Galaxy like on the servers.
if [ ! -d "${HOME}/.ansible/roles/geerlingguy.docker" ]; then
    ansible-galaxy role install -r ansible/requirements.yml -p "${HOME}/.ansible/roles"
fi

ansible-playbook \
    --inventory /src/tests/orca-server/hosts.yml \
    --extra-vars "target_host=localhost" \
    ansible/playbooks/main.yml "$@"
