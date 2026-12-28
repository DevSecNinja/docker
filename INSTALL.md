# Installation Guide for New Servers

This guide provides step-by-step instructions for setting up a new server with Ansible Pull configuration.

## Prerequisites

- A fresh Debian 13 (Trixy) or Ubuntu 24.04+ server
- Root or sudo access
- Internet connectivity
- Git installed (if not, will be installed automatically)

## Quick Start

For a quick setup, run the following one-liner on your new server:

```bash
curl -fsSL https://raw.githubusercontent.com/DevSecNinja/docker/main/ansible/scripts/ansible-pull.sh | sudo bash
```

## Manual Installation

### Step 1: Install Dependencies

```bash
# Update package lists
sudo apt-get update

# Install Ansible and Git
sudo apt-get install -y ansible git python3-pip

# Install required Ansible collections
ansible-galaxy collection install community.general ansible.posix community.docker
```

### Step 2: Install External Roles

```bash
# Clone this repository temporarily or install roles directly
ansible-galaxy role install geerlingguy.docker
```

### Step 3: Run Ansible Pull

```bash
# Run ansible-pull to configure the server
sudo ansible-pull \
    --url https://github.com/DevSecNinja/docker.git \
    --checkout main \
    --directory /var/lib/ansible/local \
    --inventory ansible/inventory/hosts.yml \
    --extra-vars "target_host=$(hostname)" \
    --only-if-changed \
    ansible/playbooks/main.yml
```

## Server-Specific Configuration

### svlazext Configuration

For svlazext, ensure the following:

1. Hostname is set correctly:
   ```bash
   sudo hostnamectl set-hostname svlazext
   ```

2. Create an `ansible` user (recommended):
   ```bash
   sudo adduser ansible
   sudo usermod -aG sudo ansible
   echo "ansible ALL=(ALL) NOPASSWD:ALL" | sudo tee /etc/sudoers.d/ansible
   ```

3. (Optional) Configure GitHub SSH keys installation:

   To enable automatic SSH key installation from your GitHub profile, you need to:
   - Add `github_ssh_keys` to your `server_features` list
   - Set `github_ssh_keys_username` to your GitHub username

   You can add both settings to the same host_vars file:

   ```bash
   # Create or update host_vars file
   sudo mkdir -p /var/lib/ansible/local/ansible/inventory/host_vars
   sudo tee /var/lib/ansible/local/ansible/inventory/host_vars/svlazext.yml <<EOF
   ---
   # Your GitHub username for SSH key installation
   github_ssh_keys_username: YourGitHubUsername
   EOF
   ```

   Then add `github_ssh_keys` to your server's `server_features` in the inventory
   file (`ansible/inventory/hosts.yml`):

   ```yaml
   svlazext:
     ansible_host: svlazext.local
     ansible_user: ansible
     server_features:
       - github_ssh_keys  # Add this line
       - docker
       - ufw
       # ... other features
   ```

   The role will fetch your public SSH keys from `https://github.com/YourGitHubUsername.keys`
   and add them to the `ansible` user's `authorized_keys` file.

4. (Optional) Set up Chezmoi dotfiles repository URL in host variables:
   ```bash
   # Create host_vars file (or add to existing one)
   sudo mkdir -p /var/lib/ansible/local/ansible/inventory/host_vars
   sudo tee -a /var/lib/ansible/local/ansible/inventory/host_vars/svlazext.yml <<EOF
   chezmoi_repo_url: "https://github.com/YourUsername/dotfiles.git"
   EOF
   ```

### svldev Configuration

For svldev (Development/Management Server), the following steps are largely automated:

**Automated Steps:**

- ✅ Ansible user creation with sudo privileges (`system_setup` role)
- ✅ Docker group membership for specified users (`geerlingguy.docker` role)
- ✅ SSH service configuration (`system_setup` role)

**Manual Steps:**

1. Set hostname (run before first ansible-pull):
   ```bash
   sudo hostnamectl set-hostname svldev
   ```

2. (Optional) Customize server-specific variables by creating a host_vars file:
   ```bash
   # Create host_vars file for server-specific configuration
   sudo mkdir -p /var/lib/ansible/local/ansible/inventory/host_vars
   sudo tee /var/lib/ansible/local/ansible/inventory/host_vars/svldev.yml <<EOF
   ---
   # Chezmoi dotfiles configuration
   chezmoi_repo_url: "https://github.com/YourUsername/dotfiles.git"

   # Users to add to docker group (managed by geerlingguy.docker role)
   docker_users:
     - ansible
     - jean-paul

   # Any other server-specific variables
   EOF
   ```

3. Verify SSH access after provisioning (for VS Code Remote Development):
   ```bash
   # Test SSH access from your local machine
   ssh ansible@svldev.local
   ```

**Note:** The ansible user is created by the `system_setup` role, and docker group membership is managed by the `geerlingguy.docker` role. If running under a different initial user (e.g., jean-paul), ansible-pull will create the ansible user and subsequent runs can use that user.

### svlazorca Configuration

svlazorca is an Azure VM dedicated to AI coding agents. It is kept apart from the
other servers: it gets no `git_repos`, so none of the other repositories are
cloned there. The baseline in `ansible/inventory/host_vars/svlazorca.yml` covers
`system_setup`, `github_ssh_keys`, `ufw`, `ansible_pull_setup` and `maintenance`.

**The VM in Azure:**

- Debian 13 (trixie) arm64, size Standard_D2ps_v6 (Azure Cobalt 100, 2 vCPU,
  8 GiB, SCSI disk controller), West Europe zone 1, Trusted launch with Secure
  Boot and vTPM
- 64 GiB StandardSSD_LRS OS disk
- A public IP with an NSG that only allows SSH (22/tcp) inbound
- Admin user `jean-paul` with an Ed25519 key, no cloud-init
- System-assigned managed identity on, Azure auto-shutdown off

**Automated by Ansible:**

- ✅ Key-only SSH without root login (`sshd_hardening_enabled: true`)
- ✅ UFW allows only SSH (22/tcp) inbound (`ufw_allowed_ports: []`)
- ✅ GitHub SSH keys for `jean-paul`, next to the key Azure installed
- ✅ Hourly ansible-pull timer and the maintenance timers

**Manual Steps:**

1. Limit the NSG's SSH rule to your home IP address. Run this where the Azure CLI
   is signed in, with your resource group, NSG and rule names:

   ```bash
   az network nsg rule update \
       --resource-group <resource-group> \
       --nsg-name <nsg-name> \
       --name <ssh-rule-name> \
       --source-address-prefixes "<home-ip>/32"
   ```

2. Sign in as `jean-paul` and check the hostname:

   ```bash
   ssh jean-paul@<public-ip>
   hostnamectl hostname
   # Only if it does not print svlazorca:
   sudo hostnamectl set-hostname svlazorca
   ```

3. Run ansible-pull:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/DevSecNinja/docker/main/ansible/scripts/ansible-pull.sh | sudo bash
   ```

4. Check the result. Keep this SSH session open and test a new login in a second
   terminal before you close it:

   ```bash
   sudo sshd -T | grep -E '^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin) '
   sudo ufw status verbose
   systemctl list-timers ansible-pull.timer maintenance-daily.timer maintenance-weekly.timer
   ```

   `sshd -T` should print `no` for all three settings, and UFW should only allow
   22/tcp.

**Note:** Weekly maintenance reboots the VM on Saturday at 08:00
(`maintenance_weekly_reboot_enabled`).

#### Orca server on svlazorca

The `orca_server` role installs a [Remote Orca Server](https://orca.dev/docs/remote-servers)
for the dedicated `orca` account, with rootless Docker. The server listens on
`127.0.0.1:6768` only; you reach it through an SSH tunnel as `orca`. See
[the role README](ansible/roles/orca_server/README.md) for the design.

1. Create a fine-grained personal access token on your own GitHub account
   (**Settings → Developer settings → Personal access tokens → Fine-grained
   tokens → Generate new token**):

   - **Expiration:** 90 days
   - **Repository access:** Only select repositories →
     `DevSecNinja/home-assistant-trek`
   - **Repository permissions:** Contents read and write, Pull requests read
     and write, Issues read and write, Actions read-only, Commit statuses
     read-only, Metadata read-only
   - **Account permissions:** Copilot Requests
   - Optional: **Workflows** read and write, if agents should change files in
     `.github/workflows`

   Store the token in 1Password.

2. Sign in to GitHub as `orca` from your own computer. `op read` pipes the
   token from 1Password through SSH into `gh auth login --with-token`, so it is
   never typed and never lands in shell history, this repository or Ansible.
   Replace the 1Password reference with your item's:

   ```bash
   op read "op://<vault>/<item>/credential" | ssh orca@<public-ip> 'gh auth login --with-token && gh auth setup-git && gh auth status'
   ssh orca@<public-ip> 'git config --global user.name "Orca agent (svlazorca)" && git config --global user.email "14926452+DevSecNinja@users.noreply.github.com"'
   ```

   GitHub Copilot CLI (`copilot`) uses the same `gh` sign-in.

3. Pair the Orca desktop app. On your own computer, forward the port and leave
   it running:

   ```bash
   ssh -N -L 6768:127.0.0.1:6768 orca@<public-ip>
   ```

   In a second terminal, create an access link:

   ```bash
   ssh orca@<public-ip> orca-ide pair --address 127.0.0.1
   ```

   In Orca, open **Settings → Remote Orca Servers → Add server**, paste the
   link and click **Add server**. Treat the link like a password.

4. Start agents in **Manual** permission mode, so they ask before they run
   commands or change files.

5. Optional: pair the Orca iOS (or Android) app without the desktop app,
   through Orca Relay. The server keeps an outbound connection to Orca's
   Relay service, stays bound to `127.0.0.1`, and the NSG and UFW stay as they
   are. Relay needs the server signed in to your Orca account:

   ```bash
   ssh orca@<public-ip>
   orca-ide auth login              # open the printed link in any browser (the phone works), sign in, check the code, approve
   orca-ide auth status
   orca-ide pair --mobile --relay   # prints a QR code and an orca://pair link
   ```

   In the app, tap **Pair** and scan the QR code, or paste the
   `orca://pair?code=...` link if the QR code does not scan. Move the link to
   the phone through 1Password, never through chat or email. Then run
   `orca-ide pair devices`: only your phone should be listed. Replace a link
   that may have leaked before it was used with
   `orca-ide pair --mobile --relay --rotate`.

   - The server must stay signed in for the phone to connect.
   - Orca seals the sign-in with a key stored next to it, so anything that runs
     as `orca`, including the agents, can read your Orca account session.
   - A paired phone can read files, type into terminals and control agents on
     svlazorca. Keep it locked.
   - Revoke a phone with `orca-ide pair devices` and
     `orca-ide pair revoke <id>` as `orca`. Revoking disconnects the phone at
     once; Relay cleanup needs the VM online. `orca-ide auth logout` turns
     Relay off completely.

Check the server as `orca`:

```bash
systemctl --user status orca-server.service docker.service
docker run --rm hello-world
```

#### Idle auto-stop for svlazorca

The `azure_idle_reporter` role tags svlazorca with `IdleHeartbeat` and
`IdleSince` every 5 minutes, so the az-vm-start-stop function can deallocate
the VM once it has been idle for `AutoStopIdleMinutes`. SSH sessions or
connections, the Orca port, agent CLIs and Orca agents running as `orca`, and
a 15-minute load of 0.5 or more all count as activity. See
[the role README](ansible/roles/azure_idle_reporter/README.md) for the details.

Run this once where the Azure CLI is signed in. The managed identity is
already on; the first command is a no-op then.

```bash
rg=<resource-group>
az vm identity assign --resource-group "$rg" --name svlazorca
vm_id=$(az vm show --resource-group "$rg" --name svlazorca --query id --output tsv)
principal_id=$(az vm show --resource-group "$rg" --name svlazorca --query identity.principalId --output tsv)
az role assignment create --assignee-object-id "$principal_id" --assignee-principal-type ServicePrincipal \
    --role "Tag Contributor" --scope "$vm_id"
az tag update --resource-id "$vm_id" --operation Merge --tags AutoStopIdleMinutes=60
```

Check it on the VM:

```bash
journalctl -u azure-idle-reporter.service -n 20
```

Start the VM again from the Azure portal or the Azure app when you need it.
Azure's own auto-shutdown schedule stays off; it is optional.

## Automated Runs with Cron

To automatically check for configuration updates, set up a cron job:

```bash
# Create a cron job to run every hour
sudo tee /etc/cron.d/ansible-pull <<EOF
# Run ansible-pull every hour to check for configuration updates
0 * * * * root /var/lib/ansible/local/ansible/scripts/ansible-pull.sh
EOF
```

Or use systemd timer (recommended for better logging):

```bash
# Create systemd service
sudo tee /etc/systemd/system/ansible-pull.service <<EOF
[Unit]
Description=Ansible Pull Service
After=network-online.target

[Service]
Type=oneshot
ExecStart=/var/lib/ansible/local/ansible/scripts/ansible-pull.sh
User=root
StandardOutput=journal
StandardError=journal
EOF

# Create systemd timer
sudo tee /etc/systemd/system/ansible-pull.timer <<EOF
[Unit]
Description=Run Ansible Pull Hourly
Requires=ansible-pull.service

[Timer]
OnBootSec=5min
OnUnitActiveSec=1h
Unit=ansible-pull.service

[Install]
WantedBy=timers.target
EOF

# Enable and start the timer
sudo systemctl daemon-reload
sudo systemctl enable ansible-pull.timer
sudo systemctl start ansible-pull.timer
```

## Verification

### Check Ansible Pull Status

```bash
# View recent ansible-pull logs
sudo journalctl -u ansible-pull.service -n 50

# Follow logs in real-time
sudo journalctl -u ansible-pull.service -f
```

### Verify Docker Installation

```bash
# Check Docker version
docker --version

# Check Docker service status
sudo systemctl status docker

# Test Docker
sudo docker run hello-world
```

### Verify Traefik Deployment

```bash
# Check if Traefik container is running
sudo docker ps | grep traefik

# Access Traefik dashboard (if enabled)
# Open browser to http://<server-ip>:8080
```

### Verify Chezmoi Installation

```bash
# Check Chezmoi version
chezmoi --version

# Check Chezmoi status
chezmoi status
```

## Troubleshooting

### Ansible Pull Fails

1. Check the service logs:
   ```bash
   sudo journalctl -u ansible-pull.service -n 100
   ```

2. Run ansible-pull manually with verbose output:
   ```bash
   sudo ansible-pull -vvv \
       --url https://github.com/DevSecNinja/docker.git \
       --checkout main \
       --directory /var/lib/ansible/local \
       --inventory ansible/inventory/hosts.yml \
       --extra-vars "target_host=$(hostname)" \
       ansible/playbooks/main.yml
   ```

### Docker Installation Issues

1. Check Docker service:
   ```bash
   sudo systemctl status docker
   sudo journalctl -u docker -n 50
   ```

2. Verify Docker group membership:
   ```bash
   groups
   # If you're not in the docker group:
   sudo usermod -aG docker $USER
   newgrp docker
   ```

### Traefik Issues

1. Check container logs:
   ```bash
   sudo docker logs traefik
   ```

2. Verify configuration:
   ```bash
   sudo cat /etc/traefik/traefik.yml
   ```

### Network Connectivity Issues

1. Ensure firewall allows required ports:
   ```bash
   # For UFW
   sudo ufw allow 80/tcp
   sudo ufw allow 443/tcp
   sudo ufw allow 8080/tcp
   ```

## Adding New Servers

To add a new server to the infrastructure:

1. Add the server to `ansible/inventory/hosts.yml`:
   ```yaml
   all:
     children:
       application_servers:
         hosts:
           svlazext:
             ansible_host: svlazext.local
             # ... existing config ...
           NEWSERVER:
             ansible_host: newserver.local
             ansible_user: ansible
             ansible_become: true
             server_features:
               - docker
               # Add other features as needed
   ```

2. (Optional) Create host-specific variables in `ansible/inventory/host_vars/NEWSERVER.yml`

3. Run the installation steps on the new server

## Security Notes

- **GitHub SSH Keys**: You must explicitly configure your GitHub username in `github_ssh_keys_username`
  to use this feature. The role will fail if not configured, preventing unauthorized access.
  Only your configured GitHub username's SSH keys will be installed.
- This setup currently has no secrets management configured
- Traefik dashboard is accessible without authentication in the default setup
- For production use, implement:
  - Secrets management (Ansible Vault, HashiCorp Vault, etc.)
  - Authentication for Traefik dashboard
  - SSL/TLS certificates (Let's Encrypt integration)
  - Firewall rules
  - SSH key-based authentication via GitHub keys

## Next Steps

- Configure GitHub SSH keys with your own username for secure access
- Configure Chezmoi with your dotfiles repository
- Set up SSL certificates for Traefik
- Add more services and containers
- Implement secrets management
- Configure monitoring and logging

## Support

For issues or questions, please open an issue in the repository.
