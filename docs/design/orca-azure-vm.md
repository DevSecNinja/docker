# Orca agent server on Azure (svlazorca)

**Status on 2027-01-01:** the VM and its Azure resources exist. Its host
configuration is built, and most of it is tested on the VM, but none of it is
merged yet: it sits in the open PR stack #252 (#245, #250, #251, #254). Items
marked **Open** are not decided or not done. This document describes what was
decided and built; the earlier research record (#264) was closed unmerged.

## Purpose and scope

- svlazorca runs a Remote Orca Server ([orca.dev](https://orca.dev), D184), so
  AI coding agents can work from the Orca desktop or iOS app.
- The agents work on one repository: DevSecNinja/home-assistant-trek (Q190).
- It is a separate VM from svlazdev, which holds the owner's other
  repositories. In the owner's words: "I don't want to mix that up." The host
  therefore has no `git_repos` feature, no rootful Docker and no `docker`
  group, and the agents' GitHub token only reaches that one repository.
- Out of scope: other repositories, exposing the Orca port to the network, and
  Orca's own remote self-update.

## Decisions

| ID      | Decision                                                                                                                                                                             | Where                                                                    |
| ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------ |
| D184    | Run a Remote Orca Server on a dedicated Azure VM                                                                                                                                     | This document                                                            |
| Q190    | Agents work on DevSecNinja/home-assistant-trek only                                                                                                                                  | [GitHub access](#github-access)                                          |
| D186    | Native `orca-server` tarball, Renovate-pinned; dedicated `orca` user; rootless Docker; Orca bound to `127.0.0.1:6768` and reached over SSH                                           | #251                                                                     |
| D191(a) | Agent commits are unsigned; the owner squash-merges                                                                                                                                  | [GitHub access](#github-access)                                          |
| D194    | Idle auto-stop: the VM reports idleness through its own tags and an Azure Function deallocates it                                                                                    | #254, DevSecNinja/az-vm-start-stop#187, DevSecNinja/az-vm-start-stop#190 |
| D202    | The same key-only SSH hardening on svlazext, svlazdev and svldev                                                                                                                     | #250                                                                     |
| D213    | Approved 2027-01-01 ("D213 yes"): per-path `.trivyignore.yaml` entry for DS-0002 on the test Containerfile, expiring 2027-03-31; the shared lint passes the file with `--ignorefile` | #251, DevSecNinja/.github#848                                            |
| D321    | No journal shipping from svlazorca for now                                                                                                                                           | DevSecNinja/truenas-apps#1917                                            |
| Q317    | svlazext stays deallocated so svlazorca can run                                                                                                                                      | Azure                                                                    |
| Relay   | Pair the phone through Orca Relay (owner: "Ok lets go with relay for now then.")                                                                                                     | [Mobile access](#mobile-access)                                          |

## Architecture

```mermaid
flowchart LR
    laptop["Owner's computer"] -- "SSH 22/tcp (NSG: owner's IP only)" --> sshd
    phone["iPhone (Orca app)"] -- "Orca Relay" --> relay["Orca Relay service"]
    subgraph vm["svlazorca (Debian 13 arm64)"]
        sshd["sshd (key-only)"]
        subgraph orcauser["user orca (no sudo)"]
            orca["orca-ide serve<br/>127.0.0.1:6768"]
            docker["rootless Docker"]
            agents["agents: Copilot CLI, gh"]
        end
        reporter["azure-idle-reporter<br/>(root timer)"]
    end
    orca -- "outbound" --> relay
    agents -- "fine-grained PAT" --> github["GitHub:<br/>home-assistant-trek"]
    reporter -- "IMDS token (root only)" --> arm["Azure Resource Manager:<br/>VM tags"]
    func["az-vm-start-stop function"] -- "reads tags, deallocates" --> arm
```

## Azure VM

| Property       | Value                                                                                  |
| -------------- | -------------------------------------------------------------------------------------- |
| Resource group | `rg-svlazorca`                                                                         |
| Size           | Standard_D2ps_v6 (2 vCPU, 8 GiB, Azure Cobalt 100 arm64; SCSI only, no temporary disk) |
| Image          | Debian 13 (trixie) arm64                                                               |
| OS disk        | 64 GiB Standard SSD (E6)                                                               |
| Security type  | Trusted launch                                                                         |
| Identity       | System-assigned managed identity, with Tag Contributor scoped to this VM only          |
| Auto-shutdown  | Off (idle auto-stop replaces it, see [Idle auto-stop](#idle-auto-stop))                |
| Admin user     | `jean-paul`                                                                            |
| Network        | Public IP; the NSG allows only SSH (22/tcp) from the owner's IP                        |
| DNS            | `svlazorca.${DOMAINNAME}`, an AdGuard A record (DevSecNinja/truenas-apps#1736)         |
| Cost           | About $58 per month while running; deallocating stops the compute charge               |

The owner's SSH config (DevSecNinja/dotfiles#1259) has three hosts:

- `svlazorca.${DOMAINNAME}`: the admin user.
- `svlazorca-orca`: user `orca`, with `ForwardAgent no`.
- `svlazorca-orca-tunnel`: user `orca`, with `LocalForward 6768` for the Orca
  desktop app.

## Host configuration

svlazorca pulls this repository with Ansible Pull like the other hosts. It
sits in its own `agent_servers` inventory group, a child of `docker_servers`
only to reuse the pinned Docker package versions; it does not get the `docker`
feature. Its features are `system_setup`, `github_ssh_keys`, `ufw`,
`ansible_pull_setup`, `maintenance`, `orca_server` and `azure_idle_reporter`.

| PR   | Content                                                                                                  | Status                                                                  |
| ---- | -------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------- |
| #245 | svlazorca in the inventory with the baseline roles; key-only SSH without root login; UFW allows SSH only | Tested on the VM                                                        |
| #250 | D202: the same SSH hardening on svlazext, svlazdev and svldev                                            | Not yet applied; those hosts pick it up on the first pull after merge   |
| #251 | `orca_server` role                                                                                       | Tested on the VM (arm64): Orca 1.4.309, gh 2.107.0, Copilot CLI 1.0.125 |
| #254 | `azure_idle_reporter` role                                                                               | **Open:** the owner's pre-merge test on the VM                          |
| #247 | Fails the roles install test when the `geerlingguy.docker` role is missing (outside the stack)           | Open PR                                                                 |

## Orca server

The `orca_server` role (#251):

- **Account.** A dedicated `orca` user without sudo and outside the `docker`
  group, with lingering on. Its `authorized_keys` holds only the owner's GitHub
  SSH keys.
- **Containers.** Rootless Docker for `orca`, with `DOCKER_HOST` set for the
  account. The system `docker.service`, `docker.socket` and
  `containerd.service` are masked, so no rootful daemon runs.
- **Release.** The `orca-server-linux-{x64,arm64}.tar.gz` asset from the
  stablyai/orca GitHub releases, installed root-owned in `/opt/orca-server`.
  The SHA-256 per version and architecture is pinned in the role defaults, not
  read from the release. A Renovate custom manager bumps the version and
  checksums after 14 days and never automerges.
- **Service.** A systemd user unit for `orca` runs
  `orca-ide serve --bind 127.0.0.1 --port 6768 --pairing-address 127.0.0.1 --refuse-public --no-pairing`.
  It does not use `--supervise`, so the version only changes through Renovate.
  UFW opens nothing for Orca.
- **Agent tools.** `gh` and GitHub Copilot CLI, installed for `orca` with mise
  and pinned in the role (Renovate keeps them current).
- **Desktop access.** Over SSH only: the `svlazorca-orca-tunnel` host forwards
  the port, and `ssh svlazorca-orca orca-ide pair --address 127.0.0.1` pairs
  the desktop app.
- **Agent permissions.** The role does not set a permission mode, and Orca
  1.4.309 starts new agents with full access by default. The owner selects
  Orca's Manual permission mode, not yolo, and checks it before starting
  agents (an owner step in the role README).
- **Model picker.** Orca does not expose Copilot's Fusion routing profiles or
  context tier yet (stablyai/orca#61000, stablyai/orca#70848).

## GitHub access

- A fine-grained personal access token on the owner's account, limited to
  DevSecNinja/home-assistant-trek:
  - Repository: Contents, Pull requests and Issues read and write; Actions,
    Commit statuses and Metadata read.
  - Account: Copilot Requests.
  - Expiry: 90 days.
- The token lives in 1Password and never in this repository or in Ansible. The
  owner pipes it through SSH:
  `op read "op://<vault>/<item>/credential" | ssh svlazorca-orca 'gh auth login --with-token && gh auth setup-git'`.
  Copilot CLI uses the same `gh` token.
- D191(a): agent commits are unsigned. The owner reviews each PR and
  squash-merges it, so `main` only gets his signed squash commits.

## Mobile access

The iPhone is paired through Orca Relay, without the desktop app. The
`orca-ide` commands below run on the VM as `orca` (`ssh svlazorca-orca`): Orca
finds the running server through the calling user's home directory, so they
fail from the admin account.

- `orca-ide auth login` signs the server in to the owner's Orca account, then
  `orca-ide pair --mobile --relay` prints a QR code and an `orca://pair` link.
- The server keeps an outbound connection to Relay and stays bound to
  `127.0.0.1`. The NSG and UFW are unchanged.
- The Relay credentials are stored in `orca`'s home directory, so the agents
  running as `orca` can read them.
- `orca-ide pair devices` lists paired phones, `orca-ide pair revoke <id>`
  removes one, and `orca-ide auth logout` turns Relay off.
- Local pairing would need an open port on the VM. If Relay is dropped,
  Tailscale is the fallback.

## Idle auto-stop

D194 splits the work between the VM and an Azure Function.

**On the VM** (`azure_idle_reporter`, #254): a root systemd timer runs every 5
minutes, and 15 seconds after boot.

- It counts the VM as busy when any of these holds:
  - a user is logged in;
  - a TCP connection is established on port 22 or 6768;
  - an agent CLI runs as `orca`;
  - an Orca agent is working, blocked or waiting;
  - the 15-minute load average is 0.5 or more.
- A check that cannot run also counts as busy.
- It writes only two tags on its own VM, through an IMDS token and the Azure
  Resource Manager tags API:
  - `IdleHeartbeat` on every run;
  - `IdleSince` from the moment the VM became idle, deleted while it is busy,
    after every boot and at shutdown.
- It fails safe: with an unsynchronised clock, or when IMDS or ARM fails, it
  writes nothing and the heartbeat goes stale.
- It never writes `AutoStopIdleMinutes`.
- A UFW owner-match rule lets only root reach IMDS, so the agents cannot get
  the managed identity token. The role warns when UFW is missing or inactive.

**In Azure** (DevSecNinja/az-vm-start-stop#187, DevSecNinja/az-vm-start-stop#190):

- The function deallocates an opted-in VM once `IdleSince` is older than its
  `AutoStopIdleMinutes` tag and `IdleHeartbeat` is fresh (under 15 minutes).
- It skips a VM for a post-start grace period, measured with Resource Health,
  and skips it when that status is unknown.
- It deletes a stale `IdleSince` from stopped or deallocated VMs.

**Status:** Tag Contributor is granted. The owner sets
`AutoStopIdleMinutes=60` only after the reporter has been tested on the VM and
both tags appear.

## Observability

svlazorca has no network path to svlnas (it is not on the VPN), so its journal
is not shipped anywhere for now (D321, DevSecNinja/truenas-apps#1917). Logs stay
on the VM: `journalctl` as the admin user, and `journalctl --user` as `orca` for
the Orca server and rootless Docker.

## Security summary

- **Network.** Only SSH is reachable: the NSG is limited to the owner's IP, UFW
  allows 22/tcp only, and `sshd` is key-only without root login. Orca listens
  on loopback and refuses public binds.
- **Admin and agent separation.** The agents run as `orca` without sudo and
  without the `docker` group. Rootless Docker keeps containers inside that
  account. Orca's approval prompts are not enforced by the host: they depend
  on the owner choosing Manual permission mode in Orca.
- **What an agent can reach.** Everything `orca` can: the PAT (one
  repository), its own containers and the Relay credentials. It cannot reach
  the managed identity token (IMDS is root only) or the owner's other
  repositories.
- **Supply chain.** The Orca release is checksum-pinned per architecture and
  the tools are version-pinned. Renovate updates them after a 14-day soak.
- **Unsigned commits.** D191(a) accepts unsigned agent commits on PR branches;
  `main` only gets the owner's squash merges.

## Open items and next steps

1. **CI.** Ansible Galaxy returned 503 from 26 December until 1 January,
   which kept the Bats and container test jobs red. After it recovered, the
   Bats and the x64 and arm64 container tests of the `orca_server` role pass
   on the stack. Trivy DS-0002 on #251 stays red until the D213 exception
   reaches the shared lint (next item).
2. **D213 exception in the lint.** #251 carries the approved
   `.trivyignore.yaml` entry. The shared lint passes that file to Trivy only
   after DevSecNinja/.github#848 is merged and released and this repository's
   pin of the shared lint workflow is bumped and reaches the stack.
3. **Merge.** Merge the stack in order, #245, #250, #251, #254, once the
   Trivy check on #251 is green and the real-VM test of #254 has passed.
4. **Idle auto-stop.** The owner's pre-merge test of #254 on the VM, then
   `AutoStopIdleMinutes=60` once the tags appear.
5. **PAT rotation.** Renew the token in 1Password and on the VM before its
   90-day expiry.
6. **Logs.** Ship the journal once svlazorca has a path to svlnas
   (DevSecNinja/truenas-apps#1917).
7. **svlazext.** Revisit Q317 (svlazext deallocated) when svlazorca's usage is
   clear.
