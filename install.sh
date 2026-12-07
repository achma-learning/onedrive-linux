#!/usr/bin/env bash
# install.sh: install onedrive-linux for the current user (~/.local).
# Safe to re-run (idempotent). Uses sudo only for system packages/services.
set -euo pipefail

SRC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SHARE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/onedrive-linux"
APP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
BIN_DIR="$HOME/.local/bin"
CONF_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/onedrive-linux.conf"
ONEDRIVE_DIR="$HOME/OneDrive"
ME=${USER:-$(id -un)}

# link name → script in $SHARE_DIR/bin
LINKS=(
  onedrive:onedrive
  onedrive-open:onedrive-open    odo:onedrive-open
  onedrive-vm:onedrive-vm        odvm:onedrive-vm
  onedrive-sync:onedrive-sync    ods:onedrive-sync
  onedrive-status:onedrive-status odst:onedrive-status
  onedrive-stop:onedrive-stop    odx:onedrive-stop
)
# names from older releases, removed if (and only if) they point into SHARE_DIR
LEGACY_LINKS=(odv)

DESKTOP_FILES=(onedrive.desktop onedrive-open.desktop onedrive-vm.desktop onedrive-sync.desktop)

DRY=0
DEPS=1

if [[ -t 1 ]]; then B=$'\e[1m' G=$'\e[32m' Y=$'\e[33m' R=$'\e[31m' D=$'\e[2m' N=$'\e[0m'
else B='' G='' Y='' R='' D='' N=''; fi
step() { printf '\n%s==> %s%s\n' "$B" "$*" "$N"; }
ok()   { printf '%s✔%s %s\n' "$G" "$N" "$*"; }
warn() { printf '%swarning:%s %s\n' "$Y" "$N" "$*" >&2; }
die()  { printf '%serror:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }

# run CMD...: execute (or just print with --dry-run)
run() {
  printf '%s+ %s%s\n' "$D" "$*" "$N"
  if ((!DRY)); then "$@"; fi
}
# run_sh 'shell string': same, for pipelines/redirections
run_sh() {
  printf '%s+ %s%s\n' "$D" "$1" "$N"
  if ((!DRY)); then bash -c "$1"; fi
}

usage() {
  cat <<EOF
Usage: ./install.sh [--no-deps] [--dry-run]

Installs the onedrive-linux commands into ~/.local (scripts in
$SHARE_DIR, command links in $BIN_DIR), desktop launchers, a default
config and ~/OneDrive. With dependencies (default) it also installs
libvirt/QEMU, virt-viewer, jq, libnotify, curl and Syncthing via dnf or apt,
adds you to the 'libvirt' group and enables the services.

  --no-deps   skip packages, groups and system services
  --dry-run   print what would be done, change nothing
  -h, --help  show this help
EOF
}

while (($#)); do
  case $1 in
    --no-deps) DEPS=0 ;;
    --dry-run) DRY=1 ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

if ((EUID == 0)); then
  ((DRY)) || die "run this as your normal user, not root (sudo is used where needed)"
  warn "running as root (dry-run only)"
fi
((DRY)) && printf '%s(dry run: nothing will be changed)%s\n' "$Y" "$N"

# --------------------------------------------------------------------------
manual_deps() {
  cat <<'EOF'
Unsupported package manager. Install these yourself, then re-run with --no-deps:
  - QEMU/KVM + libvirt (daemon + virsh), virt-manager (optional), virt-viewer
  - syncthing (v1.27+ or v2), run as a user service: systemctl --user enable --now syncthing
  - jq, curl, libnotify (notify-send), xdg-utils, util-linux (flock, setsid)
  - add yourself to the 'libvirt' group, then log out and back in
EOF
}

install_deps() {
  if command -v dnf >/dev/null 2>&1; then
    step "Installing packages (dnf)"
    run sudo dnf install -y @virtualization virt-viewer jq libnotify syncthing curl xdg-utils
  elif command -v apt-get >/dev/null 2>&1; then
    step "Installing packages (apt)"
    run sudo apt-get update
    run sudo apt-get install -y virt-manager virt-viewer qemu-system-x86 libvirt-daemon-system \
      jq libnotify-bin curl ca-certificates xdg-utils
    step "Adding the official Syncthing apt repository (stable-v2)"
    local keyring=/etc/apt/keyrings/syncthing-archive-keyring.gpg
    run sudo mkdir -p /etc/apt/keyrings
    run sudo curl -fsSL -o "$keyring" https://syncthing.net/release-key.gpg
    run_sh "echo 'deb [signed-by=$keyring] https://apt.syncthing.net/ syncthing stable-v2' | sudo tee /etc/apt/sources.list.d/syncthing.list >/dev/null"
    run sudo apt-get update
    run sudo apt-get install -y syncthing
  else
    manual_deps
    exit 1
  fi

  step "libvirt: group, daemon, default network"
  if id -nG "$ME" 2>/dev/null | tr ' ' '\n' | grep -qx libvirt; then
    ok "$ME is already in the 'libvirt' group"
  else
    run sudo usermod -aG libvirt "$ME"
    NEED_RELOGIN=1
  fi
  # Fedora uses the modular daemons (virtqemud…); Debian the monolithic libvirtd.
  if systemctl is-enabled -q virtqemud.socket 2>/dev/null; then
    run sudo systemctl enable --now virtqemud.socket virtnetworkd.socket
  else
    run sudo systemctl enable --now libvirtd
  fi
  run_sh "sudo virsh --connect qemu:///system net-autostart default >/dev/null 2>&1 || true"
  run_sh "sudo virsh --connect qemu:///system net-start default >/dev/null 2>&1 || true"

  # firewalld (Fedora): VMs live in the 'libvirt' zone, which blocks the
  # Syncthing port by default; the VM must reach the host on 22000.
  if ((DRY)); then
    printf '%s(if firewalld is active: allow service syncthing in zone libvirt)%s\n' "$D" "$N"
  elif systemctl is-active -q firewalld 2>/dev/null &&
     sudo firewall-cmd --get-zones 2>/dev/null | tr ' ' '\n' | grep -qx libvirt; then
    if sudo firewall-cmd --permanent --zone=libvirt --query-service=syncthing >/dev/null 2>&1; then
      ok "firewalld: syncthing already allowed in the libvirt zone"
    else
      step "firewalld: allowing Syncthing from VMs (zone 'libvirt')"
      run sudo firewall-cmd --permanent --zone=libvirt --add-service=syncthing
      run sudo firewall-cmd --reload
    fi
  fi

  step "Syncthing user service"
  run systemctl --user enable --now syncthing.service
}

NEED_RELOGIN=0
if ((DEPS)); then
  install_deps
else
  step "Skipping dependencies (--no-deps)"
  for c in virsh virt-viewer syncthing jq curl notify-send xdg-open flock setsid; do
    command -v "$c" >/dev/null 2>&1 || warn "'$c' not found"
  done
fi

# --------------------------------------------------------------------------
step "Installing scripts into $SHARE_DIR"
run mkdir -p "$SHARE_DIR" "$BIN_DIR"
run rm -rf "$SHARE_DIR/bin" "$SHARE_DIR/lib" "$SHARE_DIR/i3" "$SHARE_DIR/syncthing"
run cp -R "$SRC_DIR/bin" "$SRC_DIR/lib" "$SRC_DIR/i3" "$SRC_DIR/syncthing" "$SHARE_DIR/"
run install -m 0755 "$SRC_DIR/uninstall.sh" "$SHARE_DIR/uninstall.sh"
run chmod 0755 "$SHARE_DIR"/bin/*

# ours LINK: true if LINK is a symlink into SHARE_DIR
ours() { [[ -L $1 && $(readlink "$1") == "$SHARE_DIR"/* ]]; }

step "Linking commands into $BIN_DIR"
linked=()
for pair in "${LINKS[@]}"; do
  name=${pair%%:*} target="$SHARE_DIR/bin/${pair#*:}"
  dest="$BIN_DIR/$name"
  if [[ -e $dest || -L $dest ]] && ! ours "$dest"; then
    warn "$dest exists and is not ours; left untouched (command '$name' not installed)"
    continue
  fi
  run ln -sfn "$target" "$dest"
  linked+=("$name")
done
for name in "${LEGACY_LINKS[@]}"; do
  dest="$BIN_DIR/$name"
  if ours "$dest"; then
    run rm -f "$dest"
    ok "removed legacy command '$name'"
  fi
done
ok "commands: ${linked[*]}"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) warn "$BIN_DIR is not in your PATH; add  export PATH=\"\$HOME/.local/bin:\$PATH\"  to ~/.bashrc" ;;
esac
other=$(type -ap onedrive 2>/dev/null | grep -v "^$BIN_DIR/" | head -n1 || true)
if [[ -n $other ]]; then
  warn "another 'onedrive' exists at $other; $BIN_DIR must come first in PATH for ours to win"
fi

# --------------------------------------------------------------------------
step "Config"
if [[ -e $CONF_FILE ]]; then
  ok "keeping existing $CONF_FILE"
else
  run mkdir -p "$(dirname "$CONF_FILE")"
  run install -m 0600 "$SRC_DIR/config/onedrive-linux.conf.example" "$CONF_FILE"
fi

step "Desktop launchers"
run mkdir -p "$APP_DIR"
for f in "${DESKTOP_FILES[@]}"; do
  run_sh "sed 's|@HOME@|$HOME|g' '$SRC_DIR/desktop/$f' > '$APP_DIR/$f'"
done
if command -v update-desktop-database >/dev/null 2>&1; then
  run_sh "update-desktop-database '$APP_DIR' >/dev/null 2>&1 || true"
fi

step "Local OneDrive folder"
if [[ -d $ONEDRIVE_DIR ]]; then ok "$ONEDRIVE_DIR exists"; else run mkdir -p "$ONEDRIVE_DIR"; fi
if [[ -e $ONEDRIVE_DIR/.stignore ]]; then
  ok "keeping existing $ONEDRIVE_DIR/.stignore"
else
  run install -m 0644 "$SRC_DIR/syncthing/stignore" "$ONEDRIVE_DIR/.stignore"
fi

# --------------------------------------------------------------------------
relogin="(nothing to do: already in the 'libvirt' group)"
((NEED_RELOGIN)) && relogin="Log out and back in so the new 'libvirt' group membership applies."
cat <<EOF

${G}${B}Done.${N} Next steps:
  1. $relogin
  2. Create the Windows VM and set it up: docs/windows-vm-setup.md
  3. In the host Syncthing (http://127.0.0.1:8384): add the VM as a device and
     share $ONEDRIVE_DIR with folder ID "onedrive" (Send & Receive).
  4. Put the VM's Syncthing device ID into $CONF_FILE  (VM_DEVICE_ID=...)
  5. Check everything with:  odst      then try:  onedrive  /  ods
  i3 users: include $SHARE_DIR/i3/onedrive.conf in your i3 config.
EOF
