# azure_idle_reporter

Reports whether an Azure VM is idle through two tags on the VM, so the owner's
[az-vm-start-stop](https://github.com/DevSecNinja/az-vm-start-stop) function
can deallocate it after a quiet period. A deallocated VM no longer bills
compute; a VM that is only stopped from inside still does.

Enable it with `azure_idle_reporter` in a host's `server_features`. Debian only.

## Tag contract

| Tag                   | Written by           | Meaning                                                                                                                                                                                              |
| --------------------- | -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `IdleHeartbeat`       | this role, every run | UTC time of the run, e.g. `2026-12-28T09:00:00Z`                                                                                                                                                     |
| `IdleSince`           | this role            | UTC time the VM became idle. Set on the busy-to-idle transition and kept while the VM stays idle; removed when it is busy, at shutdown (best effort) and before the first heartbeat after every boot |
| `AutoStopIdleMinutes` | the owner, in Azure  | Minutes of idleness before the function deallocates the VM. The role never writes or removes it: the function treats an empty value as invalid                                                       |

The function also rejects timestamps more than two minutes ahead of its clock,
so the role keeps chrony (or systemd-timesyncd) running and writes nothing while
the clock is not synchronised.

## How it works

A root systemd timer runs `/usr/local/libexec/azure-idle-reporter` every 5
minutes, and 15 seconds after boot to clear a stale `IdleSince` quickly. The script and its config
(`/etc/azure-idle-reporter.conf`) belong to root, so other accounts cannot
change them. It needs only `curl` and `jq`: no Azure CLI and no secrets.

1. **Checks.** The VM is busy when any check finds activity:
   - a logged-in user session (`loginctl`; the "manager" sessions systemd
     keeps for lingering accounts such as `orca` do not count)
   - an established TCP connection on a port in `azure_idle_reporter_busy_ports`
     (SSH, and the Orca port on svlazorca)
   - an agent CLI (`copilot`, `claude`, `codex`, `opencode`, `gemini`, `aider`)
     running as `azure_idle_reporter_process_user`, matched on the executable
     (also `name.exe`), the script node or python runs, or a known npm package
     entrypoint (Claude Code's `cli.js`, Copilot CLI's `npm-loader.js`), so
     `tail -f .../copilot` does not count
   - an Orca agent in the working, blocked or waiting state, from one
     `orca-ide agent list --json` run as `azure_idle_reporter_orca_user` (a
     truncated or malformed listing, or an unknown state, counts as busy)
   - a 15-minute load average at or above `azure_idle_reporter_load_threshold`

   A check that cannot run counts as busy.
2. **Identity.** It gets a managed identity token and the VM's resource ID from
   IMDS (`169.254.169.254`).
3. **Tags.** It updates the tags with
   `PATCH {resourceId}/providers/Microsoft.Resources/tags/default?api-version=2021-04-01`:
   `Merge` for `IdleHeartbeat` and `IdleSince`, and `Delete` with
   `{"IdleSince": ""}` to clear. Every busy run clears `IdleSince` before it
   writes the heartbeat, and forgets the local idle start at once, even when
   Azure cannot be reached, so the next idle run starts a new quiet period.

Every decision and its reasons go to the journal:

```bash
journalctl -u azure-idle-reporter.service -n 20
systemctl list-timers azure-idle-reporter.timer
```

**Fail-safe.** When the clock is not synchronised, or IMDS or ARM fails, the
script logs it and writes nothing (it never writes `IdleSince` then). The
heartbeat goes stale, and the function does not stop a VM with a stale
heartbeat. A failed `IdleSince` delete also skips the heartbeat.

**Shutdown.** `azure-idle-reporter-shutdown.service` runs
`azure-idle-reporter --clear` when the VM shuts down or reboots, because
Azure cannot see a reboot from inside the guest. It only deletes `IdleSince`,
with 5-second timeouts and a 20-second stop limit, and never fails, so it
cannot hold up the shutdown. It is ordered so that systemd stops the reporter
service first, so no report still running can set `IdleSince` again after
the clear. After the boot, the first run (15 seconds in)
clears `IdleSince` again before it writes a heartbeat. The function side
also guards this window
([DevSecNinja/az-vm-start-stop#190](https://github.com/DevSecNinja/az-vm-start-stop/pull/190)):
it skips a VM until Resource Health has reported it available for a grace
period after a start or reboot (`AutoSchedule__PostStartGraceMinutes`,
default 20, and also when that status cannot be read), and it deletes
`IdleSince` on opted-in VMs it finds stopped or deallocated.

**IMDS for root only.** Any local account can ask IMDS for the managed
identity's token. With `azure_idle_reporter_imds_root_only` (default) and UFW
installed, the role adds an owner-match rule to `/etc/ufw/before.rules` that
refuses IMDS to every account except root, such as `orca` and its rootless
containers. UFW only enforces that rule while it is active: the role warns
when UFW is missing or inactive (the `ufw` role enables it).

## Variables

| Variable                                | Default    | Purpose                                                 |
| --------------------------------------- | ---------- | ------------------------------------------------------- |
| `azure_idle_reporter_interval`          | `5min`     | Timer interval                                          |
| `azure_idle_reporter_check_sessions`    | `true`     | Logged-in sessions count as busy                        |
| `azure_idle_reporter_busy_ports`        | `[22]`     | Local ports whose established connections count as busy |
| `azure_idle_reporter_process_user`      | `""`       | Account whose agent CLIs count as busy (empty: skip)    |
| `azure_idle_reporter_process_names`     | agent CLIs | Executable names of those CLIs                          |
| `azure_idle_reporter_orca_user`         | `""`       | Account that runs Orca (empty: skip the Orca check)     |
| `azure_idle_reporter_load_threshold`    | `0.5`      | 15-minute load average limit                            |
| `azure_idle_reporter_require_time_sync` | `true`     | Write only with a synchronised clock                    |
| `azure_idle_reporter_imds_root_only`    | `true`     | Refuse IMDS to every account except root (UFW)          |

## Azure setup

Run these where the Azure CLI is signed in, with your resource group and VM
name:

```bash
rg=<resource-group>
vm=<vm-name>
# 1. System-assigned managed identity (skip if it is already on)
az vm identity assign --resource-group "$rg" --name "$vm"
# 2. Tag Contributor on this VM only
vm_id=$(az vm show --resource-group "$rg" --name "$vm" --query id --output tsv)
principal_id=$(az vm show --resource-group "$rg" --name "$vm" --query identity.principalId --output tsv)
az role assignment create --assignee-object-id "$principal_id" --assignee-principal-type ServicePrincipal \
    --role "Tag Contributor" --scope "$vm_id"
# 3. Opt the VM in to idle auto-stop
az tag update --resource-id "$vm_id" --operation Merge --tags AutoStopIdleMinutes=60
```

Role assignments can take a few minutes to apply. Until then ARM refuses the
writes, which the journal shows, and nothing is stopped.

## Testing

`tests/bash/azure-idle-reporter-test.bats` runs the script with mocked system
commands against a local IMDS/ARM stub (`tests/bash/fixtures/azure-stub.py`):
the idle and busy decisions, every check on its own, the boot reset, and the
fail-safe paths.
