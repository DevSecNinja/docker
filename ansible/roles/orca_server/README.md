# orca_server

Installs a [Remote Orca Server](https://orca.dev/docs/remote-servers) for a
dedicated, unprivileged account with rootless Docker. Agents started from the
Orca desktop app then run on the server, keep running while the laptop sleeps,
and use Docker without root.

Enable it with `orca_server` in a host's `server_features`. Debian 13 (trixie)
on x86_64 or aarch64 only.

## What the role sets up

| Part            | Details                                                                                                                                                                                                                                          |
| --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Account         | `orca`: no sudo, not in the `docker` group, lingering on, `authorized_keys` from the owner's GitHub keys                                                                                                                                         |
| Rootless Docker | Docker CE and the rootless extras from Docker's apt repository, run by `orca` as a systemd user service (`DOCKER_HOST=unix:///run/user/<uid>/docker.sock`). The rootful `docker`, `docker.socket` and `containerd` units are stopped and masked. |
| Orca server     | The pinned `orca-server-linux-{x64,arm64}.tar.gz` release, checked against the SHA-256 pinned in `defaults/main.yml` and unpacked root-owned into `/opt/orca-server`                                                                             |
| Service         | `orca-server.service` user unit: `orca-ide serve --bind 127.0.0.1 --port 6768 --pairing-address 127.0.0.1 --refuse-public --no-pairing`                                                                                                          |
| Agent tools     | git (apt), GitHub CLI and GitHub Copilot CLI (mise, pinned in `files/mise.toml`)                                                                                                                                                                 |

Design choices:

- **Loopback only.** The server binds to `127.0.0.1`, so no firewall port is
  opened for it. Clients reach it through an SSH tunnel as `orca`. The fixed
  `--bind` also stops a later pairing from widening the listener.
- **No remote updates.** The service runs without `--supervise`, and the files
  in `/opt/orca-server` belong to root. The version only changes through a
  Renovate PR that bumps the tag and checksums in `defaults/main.yml`.
- **Rootless Docker instead of Podman.** Agents and devcontainers expect the
  Docker CLI, Compose and the Docker socket. Ports that containers publish are
  ordinary sockets of the `orca` account, so UFW still filters them.
- **No pairing link in the journal.** `--no-pairing` keeps the secret pairing
  URL out of the logs. Create links on demand with `orca-ide pair`.

## Variables

See `defaults/main.yml` for all of them.

| Variable                                | Default                          | Purpose                                                                     |
| --------------------------------------- | -------------------------------- | --------------------------------------------------------------------------- |
| `orca_server_user`                      | `orca`                           | Account that runs the server, agents and Docker                             |
| `orca_server_github_keys_username`      | `github_ssh_keys_username`       | GitHub account whose public keys may log in as `orca`                       |
| `orca_server_releases`                  | pinned per architecture          | Release tag and tarball SHA-256 (Renovate-managed)                          |
| `orca_server_bind` / `orca_server_port` | `127.0.0.1` / `6768`             | Listener of the Orca server                                                 |
| `orca_server_extra_env`                 | `{}`                             | Extra service environment, such as `ORCA_TERMINAL_MEMORY_MAX`               |
| `orca_server_docker_packages`           | `docker_packages`, else unpinned | Docker packages; hosts in `docker_servers` get the Renovate-pinned versions |
| `orca_server_mise_tools_enabled`        | `true`                           | Install the tools in `files/mise.toml`                                      |

## Using the server

Run these on your own computer. Replace `<host>` with the server's address.

1. Forward the Orca port over SSH and leave it running:

   ```bash
   ssh -N -L 6768:127.0.0.1:6768 orca@<host>
   ```

2. In a second terminal, create an access link:

   ```bash
   ssh orca@<host> orca-ide pair --address 127.0.0.1
   ```

3. In the Orca desktop app, open **Settings → Remote Orca Servers → Add
   server**, paste the link and click **Add server**. The link is a secret:
   paste it only into your own Orca.

List or revoke paired devices with `orca-ide pair devices` and
`orca-ide pair revoke <id>` as `orca`.

Start agents in **Manual** permission mode, so they ask before they run
commands or edit files.

The Orca desktop app can also connect to `orca@<host>` as an SSH host. It then
installs its own managed server in the account's home directory, which updates
itself outside Renovate. Prefer the tunnel to this role's pinned server.

## Updating Orca

Renovate opens a PR for a new `stablyai/orca` release after 14 days (never
automerged). It updates the tag and the per-architecture SHA-256 together.
After the merge, ansible-pull installs the release and restarts the service;
running terminals and agents keep running across the restart.

## Testing

`tests/orca-server/run.sh` converges the role in a disposable Debian 13 systemd
container, checks the result, runs it again (it must report `changed=0`) and
does a check run. CI runs it on x64 and arm64.
