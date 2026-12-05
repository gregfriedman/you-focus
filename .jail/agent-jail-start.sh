#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/config.sh"

# Start a VM with Claude in jail that mounts only this project folder
limactl start \
  --name="$VM_NAME" \
  --mount-only "$PROJECT_DIR" \
  --mount-inotify \
  --set '.portForwards = [{"guestIP":"127.0.0.1","guestPortRange":[1,65535],"ignore":true},{"guestIP":"0.0.0.0","guestPortRange":[1,65535],"ignore":true}]' \
  template:ubuntu-lts

limactl shell "$VM_NAME" bash -s <<'EOF'
set -euo pipefail
# install Claude using apt so we get:
#   1) GPG signature verification
#   2) builds a week behind latest to avoid zero days
#   3) no auto-update
# (see https://code.claude.com/docs/en/setup#install-with-linux-package-managers)
sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL https://downloads.claude.ai/keys/claude-code.asc \
  -o /etc/apt/keyrings/claude-code.asc

# This is the GPG fingerprint published on the page https://code.claude.com/docs/en/setup#install-with-linux-package-managers
EXPECTED="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"
# Split lines, return the one line that starts fpr:, then return the value in the 10th column
#  which is the actual fingerprint
ACTUAL=$(gpg --show-keys --with-colons /etc/apt/keyrings/claude-code.asc \
         | awk -F: '/^fpr:/ {print $10; exit}')
# Bail if the fingerprint doesn't match what we downloaded
[ "$ACTUAL" = "$EXPECTED" ] || { echo "Claude key fingerprint mismatch: $ACTUAL" >&2; exit 1; }

# Fingerprint matches so we can continue to follow the steps described in the Anthropic URL
#  to install using apt
echo "deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main" \
  | sudo tee /etc/apt/sources.list.d/claude-code.list
sudo apt update
sudo apt install -y claude-code

# Claude should not be allowed to reconfigure its own permissions so we force only managed permissions
#  in a location that will be inaccessible to Claude which runs under the restricted agent account
sudo mkdir -p /etc/claude-code
sudo tee /etc/claude-code/managed-settings.json <<'EOF_SETTINGS'
{
  "allowManagedPermissionRulesOnly": true,
  "allowManagedMcpServersOnly": true,
  "allowedMcpServers": [],
  "autoUpdatesChannel": "stable",
  "permissions": {
    "allow": ["Read", "Grep", "Glob"],
    "deny": [
      "Read(.env)",
      "Read(.env.*)",
      "Read(**/.env)",
      "Read(**/.env.*)",
      "Read(**/secrets/**)",
      "Read(~/.ssh/**)",
      "Read(~/.aws/credentials)",
      "Read(~/.gnupg/**)",
      "Read(~/.config/gh/hosts.yml)",
      "Read(~/.npmrc)",
      "Read(**/.npmrc)",
      "Read(~/.netrc)",
      "Read(~/.pgpass)",
      "Read(~/.docker/config.json)",
      "Read(~/.kube/config)",
      "Read(~/.git-credentials)",
      "Read(~/.config/gcloud/**)",
      "Read(**/*.pem)",
      "Read(**/*.key)",
      "Read(**/id_rsa)",
      "Read(**/id_ed25519)",
      "Read(**/id_ecdsa)",
      "Read(**/*.tfvars)",
      "Read(~/.vault-token)",
      "Bash(nc *)",
      "Bash(ncat *)",
      "Bash(netcat *)",
      "Bash(telnet *)",
      "Edit",
      "Write",
      "NotebookEdit",
      "WebFetch",
      "WebSearch"
    ],
    "disableBypassPermissionsMode": "disable"
  },
  "disableAutoMode": "disable",
  "disableAllHooks": true,
  "disableSkillShellExecution": true,
  "disableClaudeAiConnectors": true,
  "disableRemoteControl": true,
  "enableArtifact": false,
  "env": { "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1" }
}
EOF_SETTINGS

# --- BEGIN firewall
# Lock down internet traffic to only allow communication with Anthropic and nothing else
sudo apt install -y nftables

# Pin the api and platform addresses now, so DNS can be blocked entirely (DNS can also be used to leak data)
API_IP=$(getent ahostsv4 api.anthropic.com | awk 'NR==1{print $1}')
PLAT_IP=$(getent ahostsv4 platform.claude.com | awk 'NR==1{print $1}')
echo "$API_IP api.anthropic.com" | sudo tee -a /etc/hosts
echo "$PLAT_IP platform.claude.com" | sudo tee -a /etc/hosts
# let the hostname resolve locally so sudo doesn't try DNS
echo "127.0.1.1 $(hostname)" | sudo tee -a /etc/hosts

sudo tee /etc/nftables.conf <<EOF_NFT
#!/usr/sbin/nft -f
flush ruleset
table inet egress {
  chain output {
    type filter hook output priority 0; policy drop;
    oif "lo" accept
    tcp sport 22 accept
    ct state established,related accept
    # this is the published cidr from Anthropic
    ip daddr 160.79.104.0/23 tcp dport 443 accept
    ip daddr { $API_IP, $PLAT_IP } tcp dport 443 accept
    reject with icmpx type admin-prohibited
  }
}
EOF_NFT
sudo nft -c -f /etc/nftables.conf || { echo "nftables config invalid" >&2; exit 1; }
# --- END firewall

# -- Begin isolated agent user
sudo useradd -m -s /bin/bash agent
# update Claude config to think that onboarding is complete so that it uses the
# oauth token that gets added in the next step
echo '{"hasCompletedOnboarding": true}' | sudo -u agent tee /home/agent/.claude.json
# -- End isolated agent user
EOF

limactl shell "$VM_NAME" sudo -iu agent claude auth login

limactl shell "$VM_NAME" bash -s <<'EOF'
  set -euo pipefail
  # enable the firewall restrictions at the next restart
  sudo systemctl enable nftables
#  # delete the file that grants passwordless sudo to the VM user
#  sudo rm /etc/sudoers.d/90-cloud-init-users
#  # test to see if passwordless sudo was actually disabled
#  sudo -n true 2>/dev/null && { echo "FAIL: sudo still works"; exit 1; } || echo "OK: sudo revoked"
EOF

# -- Begin restart
limactl stop "$VM_NAME"
limactl start "$VM_NAME"
# -- End Restart

# -- Begin verify lockdown
limactl shell "$VM_NAME" sudo -iu agent env PROJECT_DIR="$PROJECT_DIR" bash -s <<'EOF'
set -euo pipefail
  # test to see if sudo is disabled
sudo -n true 2>/dev/null && { echo "FAIL: sudo works"; exit 1; } || echo "OK: no sudo"
id | grep -Eq '\b(sudo|lxd|docker|adm)\b' && { echo "FAIL: privileged group: $(id)"; exit 1; } || echo "OK: groups"
timeout 5 getent hosts example.com >/dev/null && { echo "FAIL: DNS/host reachable"; exit 1; } || echo "OK: DNS/host blocked"
curl -sm5 https://example.com >/dev/null && { echo "FAIL: internet reachable"; exit 1; } || echo "OK: internet blocked"
touch "$PROJECT_DIR/.write-test" 2>/dev/null && { echo "FAIL: project is writable"; exit 1; } || echo "OK: project read-only"
EOF
# -- End verify lockdown

# -- Begin verify claude works
limactl shell "$VM_NAME" sudo -iu agent env PROJECT_DIR="$PROJECT_DIR" bash -s <<'EOF'
  set -euo pipefail
  claude -p "Reply with just OK" | grep -q OK && echo "OK: API reachable" || { echo "FAIL: API unreachable"; exit 1; }
EOF
# -- End verify claude works

# -- Begin verify port lockdown
# run python3 -m http.server 8123 as the agent user inside the VM, then curl -m5 localhost:8123 from the host
#  limactl shell "$VM_NAME" sudo -u agent bash -c 'cd /tmp && nohup python3 -m http.server 8123 >/dev/null 2>&1 &'
#  sleep 5
#  curl -sm5 http://localhost:8123 >/dev/null && { echo "FAIL: port forwarded"; exit 1; } || echo "OK: ports not forwarded"
#  limactl shell "$VM_NAME" sudo pkill -u agent -f http.server
# -- End verify port lockdown

echo Run agent-jail-agent.sh to start