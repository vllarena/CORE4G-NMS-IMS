#!/usr/bin/env bash
# Multi-site deployment from a control machine over SSH.
#
#   cp inventory/hosts.example.yml inventory/hosts.yml   # edit it
#   ansible-vault create playbooks/group_vars/all/vault.yml        # vault_nms_admin_password
#   ./run.sh -i inventory/hosts.yml --ask-vault-pass
#
# Each site is fully provisioned (serial: 1) before the next one starts.
#
# Useful pass-through examples:
#   ./run.sh -i inventory/hosts.yml --ask-vault-pass --limit site-253
#   ./run.sh -i inventory/hosts.yml --ask-vault-pass --check --diff   (dry run)
#   ./run.sh -i inventory/hosts.yml --ask-vault-pass -e nms_force_build=true
#
# To re-run only the checks:
#   ansible-playbook -i inventory/hosts.yml playbooks/verify.yml --ask-vault-pass
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

log()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mxx  %s\033[0m\n' "$*" >&2; exit 1; }

if ! command -v ansible-playbook >/dev/null 2>&1; then
  log "ansible-core is not installed — installing it"
  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get update -qq
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ansible-core
  elif command -v dnf >/dev/null 2>&1; then
    sudo dnf install -y ansible-core
  elif command -v brew >/dev/null 2>&1; then
    brew install ansible
  else
    die "Install ansible-core first (https://docs.ansible.com/ansible/latest/installation_guide/)."
  fi
fi
command -v ansible-playbook >/dev/null 2>&1 || die "ansible-playbook is still unavailable."

INVENTORY="inventory/hosts.yml"
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -i|--inventory) INVENTORY="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done

[[ -f "$INVENTORY" ]] || die "Inventory $INVENTORY not found. Copy inventory/hosts.example.yml to inventory/hosts.yml and edit it."

if ! grep -qE 'ansible_(host|user)' "$INVENTORY"; then
  die "$INVENTORY looks empty or unedited."
fi

log "Using $(ansible-playbook --version | head -1)"
log "Inventory: $INVENTORY"
log "Reminder: each target needs key-based SSH and passwordless sudo, or add --ask-become-pass."

ansible-playbook -i "$INVENTORY" playbooks/site.yml "${ARGS[@]}"

log "Done. Each site's UI is at http://<ansible_host>:8888/ (user admin)."
