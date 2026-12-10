#!/usr/bin/env bash
# One-command deployment of the Core4G + NMS + IMS/VoLTE stack on THIS machine.
#
#   git clone https://github.com/vllarena/CORE4G-NMS-IMS.git
#   cd CORE4G-NMS-IMS
#   sudo ./deploy/ansible/run-local.sh
#
# It installs ansible-core if needed, detects the host address, generates an
# admin password (or reuses the one already in .env), then runs the playbook
# that bootstraps the OS, Docker, MongoDB, the 17 Open5GS NFs, the NMS stack,
# the core network config, IMS/VoLTE and the subscribers.
#
# A fresh host takes roughly 40-60 minutes; most of it is the Docker image
# build and the IMS package install. Re-running is safe and much faster.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$SCRIPT_DIR"

log()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!  %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31mxx  %s\033[0m\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run it with sudo: sudo ./deploy/ansible/run-local.sh"
[[ -f "$REPO_ROOT/docker-compose.yml" ]] || die "docker-compose.yml not found in $REPO_ROOT — run this from inside a checkout."

if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04) ;;
    ubuntu:*) warn "Ubuntu ${VERSION_ID} detected; 22.04/24.04 are the tested versions." ;;
    *) warn "This kit targets Ubuntu 22.04/24.04 (found ${PRETTY_NAME:-unknown})." ;;
  esac
fi

# ── Ansible ─────────────────────────────────────────────────────────────────
install_ansible() {
  log "ansible-core is not installed — installing it"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  if apt-get install -y -qq ansible-core; then
    return 0
  fi
  warn "apt could not provide ansible-core; falling back to a private venv"
  apt-get install -y -qq python3-venv python3-pip
  python3 -m venv /opt/nms-ansible
  /opt/nms-ansible/bin/pip install --quiet --upgrade pip
  /opt/nms-ansible/bin/pip install --quiet "ansible-core>=2.14"
  export PATH="/opt/nms-ansible/bin:$PATH"
}

if ! command -v ansible-playbook >/dev/null 2>&1; then
  install_ansible
fi
command -v ansible-playbook >/dev/null 2>&1 \
  || die "ansible-playbook is still unavailable. Install ansible-core manually and re-run."
log "Using $(ansible-playbook --version | head -1)"

# ── Host address / WAN interface ─────────────────────────────────────────────
CORE_IP="${CORE_IP:-}"
if [[ -z "$CORE_IP" ]]; then
  CORE_IP="$(ip -4 route get 1.1.1.1 2>/dev/null \
    | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}')"
fi
[[ -n "$CORE_IP" ]] || CORE_IP="$(hostname -I | awk '{print $1}')"
[[ -n "$CORE_IP" ]] || die "Could not detect this host's IPv4 address. Re-run with CORE_IP=<address>."

WAN_IF="${WAN_IF:-$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')}"
[[ -n "$WAN_IF" ]] || warn "No default route found; UE internet access (NAT) will be skipped."

# ── Admin password ───────────────────────────────────────────────────────────
ENV_FILE="$REPO_ROOT/.env"

# Read an existing value out of .env (used so a re-run never rotates a secret
# that a live service is already using).
env_value() {
  [[ -f "$ENV_FILE" ]] || return 0
  grep -E "^$1=" "$ENV_FILE" 2>/dev/null | head -1 | cut -d= -f2- || true
}

NMS_PASSWORD="${FIRST_RUN_PASSWORD:-$(env_value FIRST_RUN_PASSWORD)}"
if [[ -z "$NMS_PASSWORD" && -f "$ENV_FILE" ]]; then
  die ".env exists but FIRST_RUN_PASSWORD is empty. That value is the CURRENT admin
    password on a host that has already been deployed. Re-run with:
      sudo FIRST_RUN_PASSWORD='current-admin-password' ./deploy/ansible/run-local.sh"
fi
if [[ -z "$NMS_PASSWORD" ]]; then
  NMS_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_urlsafe(12))')"
  log "Generated a first-run admin password (saved to .env during deployment)"
fi

# Grafana and the GenieACS UI ship with well-known defaults (open5gs / changeme).
# Neither should be left at the default on a host with a routable address.
GF_PASSWORD="${GF_ADMIN_PASSWORD:-$(env_value GF_ADMIN_PASSWORD)}"
[[ -n "$GF_PASSWORD" ]] || GF_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_urlsafe(12))')"

GENIEACS_JWT="${GENIEACS_UI_JWT_SECRET:-$(env_value GENIEACS_UI_JWT_SECRET)}"
[[ -n "$GENIEACS_JWT" ]] || GENIEACS_JWT="$(python3 -c 'import secrets; print(secrets.token_hex(24))')"

# ── Extra vars (password never on the command line) ─────────────────────────
VARS_FILE="$(mktemp /tmp/nms-ansible-vars.XXXXXX.json)"
trap 'rm -f "$VARS_FILE"' EXIT
chmod 600 "$VARS_FILE"

CORE_IP="$CORE_IP" WAN_IF="$WAN_IF" NMS_PASSWORD="$NMS_PASSWORD" REPO_ROOT="$REPO_ROOT" \
SITE_ID="${SITE_ID:-local}" \
NMS_IMAGES_MODE="${NMS_IMAGES_MODE:-build}" \
GF_PASSWORD="$GF_PASSWORD" GENIEACS_JWT="$GENIEACS_JWT" \
python3 - "$VARS_FILE" <<'PY'
import json, os, sys

out = {
    "core_ip": os.environ["CORE_IP"],
    "nms_public_host": os.environ["CORE_IP"],
    "wan_interface": os.environ["WAN_IF"],
    "nms_nat_interface": os.environ["WAN_IF"],
    "nms_admin_password": os.environ["NMS_PASSWORD"],
    "nms_grafana_password": os.environ["GF_PASSWORD"],
    "nms_genieacs_jwt": os.environ["GENIEACS_JWT"],
    "nms_source": "local",
    "nms_source_path": os.environ["REPO_ROOT"],
    "nms_images_mode": os.environ["NMS_IMAGES_MODE"],
    "site_id": os.environ["SITE_ID"],
}
with open(sys.argv[1], "w") as fh:
    json.dump(out, fh)
PY

# ── Run ──────────────────────────────────────────────────────────────────────
log "Deploying on $CORE_IP (NAT egress: ${WAN_IF:-none})"
log "This takes 40-60 minutes on a fresh host. Do not interrupt it."

ansible-playbook \
  -i inventory/local.yml \
  playbooks/site.yml \
  -e "@$VARS_FILE" \
  "$@"

log "Done"
cat <<EOF

  NMS UI:    http://${CORE_IP}:8888/
  User:      admin
  Password:  ${NMS_PASSWORD}

  Grafana:   http://${CORE_IP}:3000/   (admin / ${GF_PASSWORD})
  GenieACS:  http://${CORE_IP}:7000/   (see .env for GENIEACS_UI_JWT_SECRET)

  Next steps:
    - Point your eNB/gNB and test SIMs at this host.
    - The IMS domain is ims.mnc001.mcc001.3gppnetwork.org (PLMN 001/01).
    - Re-run this script at any time; it is idempotent.

  Troubleshooting:
    docker compose logs -f backend
    sudo journalctl -u open5gs-mmed -n 100
    curl -s http://127.0.0.1:8888/api/health

  The password above is also stored in ${ENV_FILE} as FIRST_RUN_PASSWORD.
  After the first login you may change it in the UI and clear that line.

EOF
