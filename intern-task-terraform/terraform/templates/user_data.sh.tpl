#!/usr/bin/env bash
#
# cloud-init user_data for intern-task-app. Runs once, as root, on first boot.
# Rendered by Terraform's templatefile(): the four dollar-brace placeholders
# below are the only interpolated values, and every other $ is left for bash.
set -euo pipefail

APP_PORT="${app_port}"
SSH_CIDR="${ssh_cidr}"
APP_USER="intern"
APP_DIR="/opt/intern-task-app"
BOOTSTRAP_LOG="/var/log/intern-task-app-bootstrap.log"

exec > >(tee -a "$BOOTSTRAP_LOG") 2>&1
echo "=== intern-task-app bootstrap started at $(date -Is) ==="

export DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------------------
# 1. Non-root operator account with passwordless sudo.
# ---------------------------------------------------------------------------
if ! id -u "$APP_USER" >/dev/null 2>&1; then
  useradd --create-home --shell /bin/bash "$APP_USER"
fi
echo "$APP_USER ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/90-$APP_USER"
chmod 0440 "/etc/sudoers.d/90-$APP_USER"
visudo -cf "/etc/sudoers.d/90-$APP_USER"

# ---------------------------------------------------------------------------
# 2. Docker from Docker's own apt repository: versioned packages from a signed
#    repo, rather than the distro's older docker.io or a curl | sh installer.
# ---------------------------------------------------------------------------
apt-get update -y
apt-get install -y --no-install-recommends ca-certificates curl gnupg ufw

install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc

CODENAME="$(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release)"
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $CODENAME stable" \
  > /etc/apt/sources.list.d/docker.list

apt-get update -y
apt-get install -y --no-install-recommends \
  docker-ce docker-ce-cli containerd.io docker-buildx-plugin
systemctl enable --now docker
docker version

# ---------------------------------------------------------------------------
# 3. The real app source and Dockerfile from intern-task-app, byte for byte.
#    Terraform embeds them base64-encoded from the files in that folder, so the
#    instance builds the same image the other task builds, not a lookalike.
# ---------------------------------------------------------------------------
install -d -m 0755 "$APP_DIR/app"
echo '${dockerfile_b64}' | base64 --decode > "$APP_DIR/Dockerfile"
echo '${app_py_b64}' | base64 --decode > "$APP_DIR/app/app.py"
chmod 0644 "$APP_DIR/Dockerfile" "$APP_DIR/app/app.py"

docker build --tag intern-task-app:local "$APP_DIR"

# ---------------------------------------------------------------------------
# 4. systemd unit: the container is a supervised service, not a `docker run`
#    that dies with the SSH session. `enable` plus Restart=always means it comes
#    back after a reboot and after a crash.
# ---------------------------------------------------------------------------
cat > /etc/systemd/system/intern-task-app.service <<UNIT
[Unit]
Description=intern-task-app (containerised)
After=docker.service network-online.target
Requires=docker.service
Wants=network-online.target

[Service]
Type=simple
Restart=always
RestartSec=5
TimeoutStartSec=0
ExecStartPre=-/usr/bin/docker rm --force intern-task-app
ExecStart=/usr/bin/docker run --rm --name intern-task-app --publish $APP_PORT:$APP_PORT --read-only --tmpfs /tmp intern-task-app:local
ExecStop=/usr/bin/docker stop intern-task-app
TimeoutStopSec=20

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now intern-task-app.service

# ---------------------------------------------------------------------------
# 5. Host firewall: default deny inbound. Only the app port is open to the
#    world; SSH only from the operator CIDR Terraform was given. This is the
#    second, host-side layer behind the security group - not "disable the
#    firewall", not "allow everything".
#
#    Known caveat, documented rather than papered over: Docker publishes ports
#    through its own DNAT/FORWARD rules, which ufw's INPUT chain does not see.
#    That is why the container is published on exactly one port - the one port
#    this box is supposed to expose. No other container port is ever published,
#    so there is nothing else for those rules to let through.
# ---------------------------------------------------------------------------
ufw --force reset >/dev/null
ufw default deny incoming
ufw default allow outgoing
ufw allow "$APP_PORT"/tcp comment 'intern-task-app'
ufw allow from "$SSH_CIDR" to any port 22 proto tcp comment 'admin ssh'
ufw --force enable
ufw status verbose

# ---------------------------------------------------------------------------
# 6. Wait for the service to actually answer before calling the bootstrap done.
#    cloud-init does not know whether the container came up, so this checks.
# ---------------------------------------------------------------------------
healthy="no"
for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:$APP_PORT/healthz" >/dev/null 2>&1; then
    healthy="yes"
    break
  fi
  sleep 2
done

echo "=== bootstrap finished at $(date -Is) - /healthz reachable: $healthy ==="
systemctl --no-pager status intern-task-app.service || true
