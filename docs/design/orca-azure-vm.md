# Orca on an Azure ARM64 development VM

**Status:** Proposed design, not implemented or integration-tested.
**Research:** 2026-12-27. **Preserved:** 2027-01-01.

This record preserves the decisions, recommendations and unresolved questions
from an earlier chat so that the chat can be archived. It concerns
[Orca](https://orca.dev/) ([stablyai/orca](https://github.com/stablyai/orca)),
not OrcaDB or the GNOME Orca screen reader.

During the original research session, no Azure VM was created, no commands were
run on a VM, no repository changes were made, and no Docker, Orca or Copilot
integration was tested. Later work reports that svlazorca exists and tracks its
baseline in [#244](https://github.com/DevSecNinja/docker/issues/244), the Orca
role in [#248](https://github.com/DevSecNinja/docker/issues/248), and idle
reporting in [#253](https://github.com/DevSecNinja/docker/issues/253). Consult
those items for subsequent decisions and current status; this record is not a
live inventory or a tested installation guide. This documentation-only change
does not deploy resources, add roles or change any existing server configuration.

## Context and requirements

The user wants a fresh Azure VM managed through this repository's Ansible Pull
workflow, with ARM64 preferred, Docker for container-based development
environments, GitHub Copilot, and secure access to only a selected set of
repositories. The user proposed restricting inbound access with an NSG to their
public IP.

The selected repositories, Azure region, VM size, image, budget and credential
delivery method have not been chosen. Debian 13 ARM64 and the architecture below
are recommendations, not approved or implemented deployment choices.

## Proposed architecture and trust boundaries

```text
Operator laptop, SSH key and Orca client
    |
    | SSH TCP 22, allowed public IPv4 /32 only
    v
Azure NIC/subnet NSG -> SSH server on Debian 13 ARM64 VM
    |
    | SSH local forwarding, client loopback -> server loopback
    v
Orca TCP 6768 on 127.0.0.1, running as unprivileged orca user
    |
    +-- persistent local profile, projects and worktrees
    +-- Copilot CLI where each agent actually executes
    +-- evaluated Docker workspace environment

Separate privileged plane: root-run Ansible Pull -> protected docker main
```

| Boundary                | Proposed control and remaining risk                                                                                                                                                                                                                       |
| ----------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Internet to VM          | Allow SSH only from the operator's public IPv4 `/32`. Deny other unsolicited inbound traffic. Review effective NIC and subnet NSGs, default VNet allow rules, lateral access and IPv6; a public-IP allow rule alone is insufficient.                      |
| Client to Orca          | Bind Orca to loopback, use SSH forwarding and `--refuse-public`, and never expose port 6768 publicly. SSH authentication and Orca pairing are separate controls; an NSG is not user authentication.                                                       |
| Runtime to host         | Run Orca as a dedicated `orca` user without sudo. Install pinned binaries under root ownership, separate from writable profile/worktrees. Worktrees are checkouts, not security sandboxes.                                                                |
| Workspace to Docker     | Evaluate rootless Docker first. Rootful Docker group membership or its socket grants effective root. Do not mount the host Docker socket, broad home directories or production credentials into untrusted agent containers; avoid privileged mode.        |
| Runtime to GitHub       | Use explicit repository selection, minimal permissions and expiring credentials. Separate Copilot model authentication from Git/API credentials where practical. Same-user arbitrary code can access credentials available to that user.                  |
| Configuration to root   | Ansible Pull executes repository and dependency code as root. Protected `main`, controlled dependencies and reviewed updates are part of the host's root trust boundary. Agent workspace credentials must not be able to change that configuration plane. |
| VM to external services | Plan explicit outbound connectivity for GitHub, Copilot, package registries and updates. An inbound NSG restriction is not an egress or data-exfiltration boundary.                                                                                       |

Tailscale/private networking and Azure Bastion are alternatives, not selected
requirements. A changed public IP needs an authenticated NSG update and a
documented recovery path, not a temporary broad allow rule.

### Orca runtime and lifecycle

Upstream documents a Linux ARM64 server-only tarball and the `orca-ide` CLI.
The Linux executable is not the screen reader's `orca`. Relevant server controls
include `--bind`, `--port`, `--pairing-address`, `--supervise`, `--no-pairing`
and `--refuse-public`.

The proposed runtime binds `127.0.0.1:6768`; the client reaches it through a local
SSH forward. Pairing addresses must match that tunnel topology. Validate this
with the actual client and pinned server before deployment, including tunnel
reconnection and client grants. Pairing links are credentials: create them
interactively, keep them out of Git and logs, and verify revocation disconnects
the intended client. Normal service startup should not emit pairing links.

Upstream describes a per-user systemd service with supervision and lingering.
Prefer that documented model; do not assume an untested system-wide unit is
equivalent. A future role must preserve customized unit settings instead of
rerunning Orca's service installer over them. The service environment, identity,
profile path and agent launch context need explicit validation.

Profiles and worktrees belong on persistent local disk, not Azure temporary
storage or an unvalidated network filesystem. Upstream notes Unix socket and
SQLite shared-memory problems on some network filesystems. The server-only
package lacks browser panes, dictation and the paired web client.

Terminal memory limits require cgroup v2 and a persistent systemd user manager;
they are not enabled automatically. Upstream can start terminals without limits
if enforcement fails, so acceptance must check actual enforcement and logs.
Restarting the server alone may leave the terminal host with its old limits.

### Docker workspace execution

Orca's experimental per-workspace environments use `orca.yaml` recipes and
lifecycle scripts for create, suspend, resume and destroy. Local Docker is one
possible provider. Installing Docker or prebuilding devcontainers does not
automatically route Orca agents into those containers.

Choose and test the actual execution path before implementing it. Rootless
Docker compatibility with Orca recipes, devcontainer tooling, networking,
volumes and ARM64 images is unverified. Container isolation also does not protect
credentials deliberately injected into the same container. Repository build
configuration and lifecycle scripts execute code and require their own trust
decision before execution.

### Copilot and selected repository access

Orca lists Copilot CLI with structured chat support, but defaults new launches
to `--yolo`. Require approval prompts (the current upstream setting is
**Ask for approval**, corresponding to the earlier manual-permission intent),
inspect agent-specific argument/environment overrides, and verify both terminal
and structured-chat launches. Existing sessions can retain their mode.
Approval settings reduce accidental execution; they do not enforce isolation.
Install and authenticate Copilot CLI on the server or workspace environment
that actually runs the agent, not only on the laptop.

For the proposed GitHub-authenticated Copilot path, use an entitled personal
account and an expiring fine-grained PAT owned by that personal account with
the **Copilot Requests** account permission. Select repositories explicitly
where applicable. Account-owned Copilot authentication does not itself grant
selected organization repositories access; establish a separate scoped Git/API
credential if needed and verify organization policy/approval.

For Git/API operations, start with selected-repository **Contents: read** for
cloning. Add contents write only if pushing is requested, pull-request write only
if managing PRs is requested, and issues or other permissions only when needed.
Prefer per-environment/per-repository credentials. A secure Git credential helper
or per-repository deploy keys can serve Git; deploy keys do not authenticate
Copilot. GitHub App installation tokens are a short-lived, repository-scoped
Git/API alternative, not a replacement for personal Copilot model entitlement.
Never embed tokens in clone URLs.

Fine-grained tokens can still read public repositories. Selected private/write
access is not a public-read or network restriction. Avoid broad OAuth credentials
or an authenticated `gh` fallback that silently defeats the intended scope.

For the ordinary headless token path, Copilot credential precedence is:
`COPILOT_GITHUB_TOKEN`, then `GH_TOKEN`, then `GITHUB_TOKEN`, stored login, then
`gh` fallback. Audit all of these sources in each execution context. Exporting a
token in an SSH shell affects descendants, not an already-running service or
structured chat. Avoid the headless plaintext `~/.copilot/config.json` fallback.

1Password or Azure Key Vault delivery are options, not selected solutions.
Secret delivery, refresh and revocation for background services and individual
workspace agents remain open. Keep secrets out of service units, Git, logs and
images. Do not claim a selected-repository boundary until positive selected
repository and negative unselected **private** repository tests succeed without
broader credentials.

## Existing repository mechanisms

These observations were checked against the worktree when this record was
preserved on this branch; links point to the implementation at that point, not
necessarily the latest state of the repository or a proposed configuration.

| Mechanism                    | Evidence and consequence                                                                                                                                                                                                                                                                                               |
| ---------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Local Ansible Pull inventory | [hosts.yml](../../ansible/inventory/hosts.yml) places development/application groups under `docker_servers` and uses `ansible_connection: local`. Add a distinct future host; do not repurpose a production host.                                                                                                      |
| Development host example     | [svlazdev.yml](../../ansible/inventory/host_vars/svlazdev.yml) enables system setup, SSH keys, Docker, UFW, package managers, chezmoi, Ansible Pull, maintenance, packages, Git repositories and devcontainer prebuild, with `compose_modules: []`. This is a reference, not a safe configuration to copy wholesale.   |
| Repository discovery         | That host's `git_repos` entry uses `github_user` to clone all non-archived public owner repositories. Do not reuse this discovery mode for the selected-repository requirement; use an explicit allowlist.                                                                                                             |
| ARM64 Docker packages        | [docker_servers.yml](../../ansible/inventory/group_vars/docker_servers.yml) maps architectures and pins both `trixie-amd64` and `trixie-arm64` package sets. This supports the proposal but does not prove Azure image/SKU or workspace image compatibility.                                                           |
| Root configuration updates   | [ansible-pull.sh](../../ansible/scripts/ansible-pull.sh) requires root, fetches `main`, resets its managed checkout to `origin/main`, installs requirements and invokes provisioning. Keep Orca projects outside that managed checkout.                                                                                |
| Firewall defaults            | [UFW defaults](../../ansible/roles/ufw/defaults/main.yml) allow SSH and ports 80/443. Propose `ufw_allowed_ports: []` and `compose_modules: []` for the new host. The [custom-rule task](../../ansible/roles/ufw/tasks/main.yml) does not expose source CIDR; do not invent a supported variable for source filtering. |
| Privileged setup user        | [system_setup](../../ansible/roles/system_setup/tasks/main.yml) creates the Ansible user and can grant passwordless sudo. This is not the Orca account. SSH acceptance of `GH_TOKEN`/`COPILOT_GITHUB_TOKEN` does not authenticate a separate service.                                                                  |
| Devcontainer scheduling      | [devcontainer_prebuild](../../ansible/roles/devcontainer_prebuild/tasks/main.yml) builds/starts environments from a projects directory and schedules prebuild/idle-stop work. It executes repository configuration; no automatic Orca worktree integration was verified.                                               |
| Orca provisioning            | [main.yml](../../ansible/playbooks/main.yml) has no Orca role. A future role needs explicit feature gating, defaults, user/service ownership, pinned download/checksum, controlled updates and recovery.                                                                                                               |

## Open decisions

| Decision          | Required before implementation                                                                                                                                                         |
| ----------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Azure placement   | Confirm ARM64 Debian image/SKU availability in the chosen region, sizing, subscription policy, disk encryption, budget and explicit outbound path.                                     |
| Access            | Confirm public IPv4 `/32`, IPv6 policy, SSH identities, tunnel/client pairing behavior and emergency recovery access. Decide whether private networking replaces public SSH.           |
| Workspace model   | Select and verify rootless Docker recipe/devcontainer integration; define permitted mounts, image architectures, network access and resource limits.                                   |
| Credentials       | Supply the repository allowlist, read/write needs, Copilot entitlement and organization approvals. Select delivery/rotation/revocation for services and agents without broad fallback. |
| Runtime packaging | Select a supported pinned Orca/Copilot release, client compatibility, root-owned installation layout, per-user service behavior and controlled manual ARM64 upgrades.                  |
| Operations        | Define backup frequency, restore objectives, alerting, patch/reboot windows, disk retention and cost limits.                                                                           |

## Future implementation outline

1. Confirm the open decisions and authorize deployment separately. Provision the
   VM/network with explicit outbound access, restricted NSGs and a tested
   recovery path.
2. Add dedicated inventory/host variables without changing existing hosts.
   Reuse Ansible Pull, Docker pinning, SSH keys, UFW and maintenance only where
   their behavior matches this design. Do not enable all-owner repository
   discovery or broad Docker group access.
3. Add a feature-gated Orca role with a dedicated unprivileged user, root-owned
   versioned installation, independently recorded checksum, persistent local
   profile and supervised per-user service. Define manual upgrade/rollback and
   client compatibility checks.
4. Install pinned Copilot tooling where agents execute, implement scoped
   credential delivery, remove broader fallback sources and verify approval
   modes. Configure and test the chosen Docker execution path explicitly.
5. Establish monitoring for service failures, ineffective memory limits, disk
   pressure, failed Ansible Pull, credential expiry and cost. Schedule OS
   maintenance and controlled restarts. Idle containers do not stop VM billing;
   plan deallocation and persistent-disk retention separately.
6. Back up profiles/worktrees and recoverable configuration using encrypted,
   access-controlled storage. Treat pairing identity and credential material as
   sensitive; avoid baking them into reusable images. Restore onto a separate
   test VM, reset identity for clones and verify reconnect/revocation behavior.

## Acceptance criteria for a future deployment

These are required checks, not results already obtained.

1. A fresh approved ARM64 VM provisions through Ansible Pull; repeated runs are
   idempotent and existing hosts remain unchanged.
2. The allowed operator can authenticate over SSH; an unauthorized public
   source cannot. Effective NSGs cover VNet/IPv6 paths. Port 6768 is not publicly
   reachable and listens only on loopback.
3. The client pairs through SSH forwarding, reconnects after disconnect/reboot,
   and loses access when its grant is revoked. No pairing link appears in logs.
4. Orca runs without sudo or rootful Docker access; its binary is not writable
   by its service user. Profile/worktrees persist across reboot on local disk.
5. Copilot makes an authenticated model request in terminal and structured chat,
   with approval prompts rather than permission-bypass flags. Restarted service
   and workspace contexts receive only their intended credentials.
6. Explicitly selected repositories clone successfully. An unselected private
   repository fails through Git and API paths with broader credential sources
   absent. Unrequested writes fail; public repository reads are not mistaken for
   a scope failure or proof of isolation.
7. The selected container recipe really executes the agent in its intended
   environment. ARM64 images, lifecycle, volumes and networking work without
   privileged mode, host Docker socket or broad host-home mounts.
8. Resource limits are enforced under load, not merely configured. Backup and
   restore, pinned upgrade/rollback, credential rotation/revocation, public-IP
   change recovery and cost alerts are exercised.

## Source record

Material Orca runtime, workspace and Copilot authentication claims were
rechecked against upstream documentation on 2027-01-01. Other links retain the
research references; recheck them when implementing.

The original 2026-12-27 snapshot recorded Orca `v1.4.324` and the ARM64 archive
`orca-server-linux-arm64.tar.gz` with SHA256
`1f292632874505dbaf863fc8395f21e94fcfc67dd89647f8b32b12ef7e69c735`.
This is historical provenance, not a latest-version recommendation or an
independently verified release signature. Choose and verify a current supported
version/checksum before implementation; at preservation time upstream still
describes manual ARM64 remote-server updates.

- [Orca remote servers](https://orca.dev/docs/remote-servers)
- [Orca ways to run and workspace recipes](https://orca.dev/docs/ways-to-run)
- [Orca supported agents and permissions](https://orca.dev/docs/agents/supported)
- [Install Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli)
- [Authenticate Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/authenticate-copilot-cli)
- [Fine-grained personal access tokens](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens)
- [Docker rootless mode](https://docs.docker.com/engine/security/rootless/)
- [Docker security](https://docs.docker.com/engine/security/)
- [Azure NSG rule evaluation](https://learn.microsoft.com/en-us/azure/virtual-network/network-security-group-how-it-works)
- [Azure default outbound access](https://learn.microsoft.com/en-us/azure/virtual-network/ip-services/default-outbound-access)
