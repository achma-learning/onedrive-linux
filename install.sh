#!/usr/bin/env bash
# install.sh: install onedrive-linux for the current user (~/.local).
#
# Install order (README "Quick start"):
#   1. scripts/setup-host.sh        KVM/libvirt, firmware, Syncthing   (asked)
#   -  the commands themselves      ~/.local/bin + launchers + config  (always)
#   2. onedrive-create-vm           Windows VM, fully unattended       (printed: run it next)
#   3. (inside the VM, automatic)   guest tools, OneDrive, Syncthing
#   4. onedrive-pair                Syncthing pairing                  (asked, if the VM is ready)
#   5. scripts/install-artcraft.sh  office apps for OneDrive files     (asked)
#   +  scripts/install-waydroid.sh  Android apps, OPTIONAL              (asked, default No;
#                                   never with --yes alone: --with-waydroid)
# Safe to re-run (idempotent).
set -euo pipefail

SRC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SHARE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/onedrive-linux"
APP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
BIN_DIR="$HOME/.local/bin"
CONF_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/onedrive-linux.conf"
ONEDRIVE_DIR="$HOME/OneDrive"

# link name → script in $SHARE_DIR/bin
LINKS=(
  onedrive:onedrive
  onedrive-open:onedrive-open      odo:onedrive-open
  onedrive-vm:onedrive-vm          odvm:onedrive-vm
  onedrive-sync:onedrive-sync      ods:onedrive-sync
  onedrive-status:onedrive-status  odst:onedrive-status
  onedrive-stop:onedrive-stop      odx:onedrive-stop
  onedrive-create-vm:onedrive-create-vm
  onedrive-fix:onedrive-fix        odfix:onedrive-fix
  onedrive-pair:onedrive-pair      odpair:onedrive-pair
  onedrive-android:onedrive-android            oda:onedrive-android
  onedrive-android-stop:onedrive-android-stop  odax:onedrive-android-stop
)
# names from older releases, removed if (and only if) they point into SHARE_DIR
LEGACY_LINKS=(odv)

DESKTOP_FILES=(onedrive.desktop onedrive-open.desktop onedrive-vm.desktop onedrive-sync.desktop)
# installed only when Waydroid is present (scripts/install-waydroid.sh also installs them)
ANDROID_DESKTOP_FILES=(onedrive-android.desktop onedrive-android-stop.desktop)

DRY=0 DEPS=1 YES=0 APPS=ask PAIR=ask WAYDROID=ask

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
# ask QUESTION DEFAULT(y|n): --yes answers yes; without a terminal → DEFAULT
ask() {
  local a
  ((YES)) && return 0
  if [[ ! -t 0 ]]; then [[ $2 == y ]]; return; fi
  read -rp "$1 [$([[ $2 == y ]] && echo Y/n || echo y/N)] " a
  a=${a:-$2}
  [[ ${a,,} == y* ]]
}

usage() {
  cat <<EOF
Usage: ./install.sh [--yes] [--no-deps] [--no-pair] [--no-apps]
                    [--with-waydroid | --no-waydroid] [--dry-run]

Installs onedrive-linux for the current user and walks through the setup:
  1. host setup (scripts/setup-host.sh: KVM/libvirt, UEFI/TPM firmware,
     Syncthing, groups, services)                                     [asked]
  -  commands in $BIN_DIR, launchers, config, ~/OneDrive
  4. Syncthing pairing with the VM (onedrive-pair), if the VM is ready [asked]
  5. office apps for OneDrive files (scripts/install-artcraft.sh)     [asked]
  +  Android apps with Waydroid (scripts/install-waydroid.sh)  [asked, default No]
Then it prints the command for step 2 (onedrive-create-vm).

  -y, --yes   answer yes to every question
  --no-deps   skip step 1
  --no-pair   skip step 4
  --no-apps   skip step 5
  --with-waydroid  install the optional Waydroid part without asking
                   (--yes alone never installs it)
  --no-waydroid    do not ask about Waydroid
  --dry-run   print what would be done, change nothing
  -h, --help  show this help
EOF
}

while (($#)); do
  case $1 in
    -y | --yes) YES=1 ;;
    --no-deps) DEPS=0 ;;
    --no-apps) APPS=no ;;
    --no-pair) PAIR=no ;;
    --with-waydroid) WAYDROID=yes ;;
    --no-waydroid) WAYDROID=no ;;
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
child_flags=()
((DRY)) && child_flags+=(--dry-run)
((YES)) && child_flags+=(--yes)

# --------------------------------------------------------------------------
# Step 1: host
# --------------------------------------------------------------------------
if ((DEPS)); then
  step "Step 1/5: host setup (KVM, libvirt, firmware, Syncthing)"
  if ask "Run scripts/setup-host.sh now (uses sudo)?" y; then
    setup_flags=(--yes)
    ((DRY)) && setup_flags+=(--dry-run)
    "$SRC_DIR/scripts/setup-host.sh" "${setup_flags[@]}" || warn "host setup reported a problem (see above)"
  else
    warn "skipped: run $SRC_DIR/scripts/setup-host.sh later"
  fi
else
  step "Step 1/5: skipped (--no-deps)"
fi

# --------------------------------------------------------------------------
# Commands
# --------------------------------------------------------------------------
step "Installing the commands into $SHARE_DIR"
run mkdir -p "$SHARE_DIR" "$BIN_DIR"
run rm -rf "$SHARE_DIR/bin" "$SHARE_DIR/lib" "$SHARE_DIR/i3" "$SHARE_DIR/syncthing" \
  "$SHARE_DIR/templates" "$SHARE_DIR/scripts" "$SHARE_DIR/docs" "$SHARE_DIR/desktop"
run cp -R "$SRC_DIR/bin" "$SRC_DIR/lib" "$SRC_DIR/i3" "$SRC_DIR/syncthing" \
  "$SRC_DIR/templates" "$SRC_DIR/scripts" "$SRC_DIR/docs" "$SRC_DIR/desktop" "$SHARE_DIR/"
run install -m 0755 "$SRC_DIR/uninstall.sh" "$SHARE_DIR/uninstall.sh"
run chmod 0755 "$SHARE_DIR"/bin/* "$SHARE_DIR"/scripts/*.sh "$SHARE_DIR/scripts/waydroid-helper"

# ours LINK: true if LINK is a symlink into SHARE_DIR
ours() { [[ -L $1 && $(readlink "$1") == "$SHARE_DIR"/* ]]; }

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

if [[ -e $CONF_FILE ]]; then
  ok "keeping existing $CONF_FILE"
else
  run mkdir -p "$(dirname "$CONF_FILE")"
  run install -m 0600 "$SRC_DIR/config/onedrive-linux.conf.example" "$CONF_FILE"
fi

run mkdir -p "$APP_DIR"
desktop_files=("${DESKTOP_FILES[@]}")
command -v waydroid >/dev/null 2>&1 && desktop_files+=("${ANDROID_DESKTOP_FILES[@]}")
for f in "${desktop_files[@]}"; do
  run_sh "sed 's|@HOME@|$HOME|g' '$SRC_DIR/desktop/$f' > '$APP_DIR/$f'"
done
if command -v update-desktop-database >/dev/null 2>&1; then
  run_sh "update-desktop-database '$APP_DIR' >/dev/null 2>&1 || true"
fi

if [[ -d $ONEDRIVE_DIR ]]; then ok "$ONEDRIVE_DIR exists"; else run mkdir -p "$ONEDRIVE_DIR"; fi
if [[ -e $ONEDRIVE_DIR/.stignore ]]; then
  ok "keeping existing $ONEDRIVE_DIR/.stignore"
else
  run install -m 0644 "$SRC_DIR/syncthing/stignore" "$ONEDRIVE_DIR/.stignore"
fi

# --------------------------------------------------------------------------
# Step 4: pairing (only once the VM exists and finished its setup)
# --------------------------------------------------------------------------
vm_ready() {
  ((DRY)) && return 1
  command -v virsh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 1
  (
    # shellcheck source=lib/common.sh
    source "$SRC_DIR/lib/common.sh"
    load_config
    vsh dominfo --domain "$VM" >/dev/null 2>&1 && [[ $(vm_state) == running ]] &&
      ga_ping && ga_file_exists 'C:\onedrive-linux\READY'
  ) 2>/dev/null
}
step "Step 4/5: Syncthing pairing"
if [[ $PAIR == no ]]; then
  ok "skipped (--no-pair)"
elif vm_ready; then
  if ask "The VM is ready. Pair Syncthing now (onedrive-pair)?" y; then
    "$SHARE_DIR/bin/onedrive-pair" || warn "pairing failed: sign in to OneDrive in the VM (odvm), then run odpair"
  fi
else
  ok "no ready VM yet: after step 2 and the OneDrive sign-in, run: odpair"
fi

# --------------------------------------------------------------------------
# Step 5: office apps
# --------------------------------------------------------------------------
step "Step 5/5: office apps for your OneDrive files (optional)"
if [[ $APPS == no ]]; then
  ok "skipped (--no-apps)"
elif ask "Install WordCraft, DeckCraft, GridCraft and PdfCraft (open-source, alpha)?" n; then
  "$SRC_DIR/scripts/install-artcraft.sh" "${child_flags[@]}" || warn "office apps: see messages above"
else
  ok "skipped: run $SRC_DIR/scripts/install-artcraft.sh any time"
fi

# --------------------------------------------------------------------------
# Optional: Waydroid (never implicit: default No, --yes alone does not install it)
# --------------------------------------------------------------------------
step "Optional: Android apps (Waydroid)"
wd_flags=()
((DRY)) && wd_flags+=(--dry-run)
if [[ $WAYDROID == no ]]; then
  ok "skipped (--no-waydroid)"
elif [[ $WAYDROID == yes ]]; then
  "$SRC_DIR/scripts/install-waydroid.sh" --yes "${wd_flags[@]}" || warn "Waydroid: see messages above"
elif ((YES)) || [[ ! -t 0 ]]; then
  ok "not installed (optional): pass --with-waydroid, or run scripts/install-waydroid.sh"
else
  read -rp "Install Waydroid (optional, ~2 GB RAM when running)? [y/N] " a
  if [[ ${a,,} == y* ]]; then
    "$SRC_DIR/scripts/install-waydroid.sh" --yes "${wd_flags[@]}" || warn "Waydroid: see messages above"
  else
    ok "skipped: run $SRC_DIR/scripts/install-waydroid.sh any time"
  fi
fi

# --------------------------------------------------------------------------
cat <<EOF

${G}${B}Done.${N} Next: ${B}step 2, create the Windows VM${N} (fully automatic, ~30-60 min):

    onedrive-create-vm                    # menu: choose the edition
    onedrive-create-vm --edition win11-iot-ltsc --accept-unverified-iso

  Read docs/windows-vm-setup.md first (licence and ISO integrity notes).
  Then: odvm → sign in to OneDrive in the VM → odpair → onedrive / ods
  i3 users: include $SHARE_DIR/i3/onedrive.conf in your i3 config.
  If setup-host added you to the 'libvirt' group: log out and back in first.
EOF
