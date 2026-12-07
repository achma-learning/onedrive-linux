#!/usr/bin/env bash
# scripts/setup-host.sh: prepare a Fedora or Debian host for the OneDrive VM:
# KVM/libvirt, UEFI + TPM firmware, ISO tools, Syncthing, groups, services.
#
# The preflight structure (checkEnv: package manager, distro, escalation tool,
# super-user group, architecture), command_exists, checkKVM and the numbered
# menu are adapted from ChrisTitusTech/linutil (MIT), files
# core/tabs/common-script.sh and core/tabs/system-setup/*/virtualization.sh.
# See NOTICE. linutil's Arch-only iptables/firewall_backend/polkit edits are
# deliberately NOT reproduced.
set -euo pipefail

# --------------------------------------------------------------------------
# Output
# --------------------------------------------------------------------------
if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
  RC=$'\e[0m' RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' CYAN=$'\e[36m' BOLD=$'\e[1m'
else
  RC='' RED='' GREEN='' YELLOW='' CYAN='' BOLD=''
fi
already() { printf '%s✔ %s%s\n' "$GREEN" "$*" "$RC"; }
doing()   { printf '%s→ %s%s\n' "$YELLOW" "$*" "$RC"; }
warn()    { printf '%s! %s%s\n' "$YELLOW" "$*" "$RC" >&2; }
fail()    { printf '%s✘ %s%s\n' "$RED" "$*" "$RC" >&2; }
die()     { fail "$*"; exit 1; }
header()  { printf '\n%s== %s ==%s\n' "$BOLD$CYAN" "$*" "$RC"; }

DRY=0 YES=0 PM_FORCE=""
ME=${USER:-$(id -un)}

command_exists() {
  local c
  for c in "$@"; do command -v "$c" >/dev/null 2>&1 || return 1; done
}

# run CMD...: print, then execute unless --dry-run
run() {
  printf '  %s$ %s%s\n' "$CYAN" "$*" "$RC"
  if ((!DRY)); then "$@"; fi
}
# as_root CMD...: execute with the escalation tool, without printing
as_root() {
  if [[ -n $ESCALATION_TOOL ]]; then "$ESCALATION_TOOL" "$@"; else "$@"; fi
}
# priv CMD...: run with the escalation tool (nothing if already root)
priv() {
  if [[ -n $ESCALATION_TOOL ]]; then run "$ESCALATION_TOOL" "$@"; else run "$@"; fi
}

usage() {
  cat <<EOF
Usage: setup-host.sh [--yes] [--dry-run] [--pm apt|dnf]

Prepares this computer to run the OneDrive Windows VM:
  packages (QEMU/KVM, libvirt, virt-install/viewer, OVMF UEFI, swtpm TPM,
  libvirt-nss, xorriso, wimlib, jq, curl, libnotify, Syncthing, Flatpak),
  'libvirt' + 'kvm' groups, libvirt daemons, the 'default' network,
  VM name resolution (nsswitch) and the Syncthing user service.

Without --yes a numbered menu asks what to do. Every step is idempotent:
green = already done, yellow = doing it now.

  -y, --yes      run the full setup without asking
  -n, --dry-run  show what would be done, change nothing
  --pm PM        force the package manager (apt or dnf)
  -h, --help     show this help
EOF
}

# --------------------------------------------------------------------------
# Preflight (linutil checkEnv style)
# --------------------------------------------------------------------------
checkArch() {
  local arch
  arch=$(uname -m)
  [[ $arch == x86_64 ]] || die "unsupported architecture '$arch': only x86_64 hosts can run the Windows x64 VM"
}

checkPackageManager() {
  if [[ -n $PM_FORCE ]]; then
    PACKAGER=$PM_FORCE
  else
    PACKAGER=""
    local pm
    for pm in apt-get dnf; do
      if command_exists "$pm"; then PACKAGER=$pm; break; fi
    done
  fi
  case $PACKAGER in
    apt | apt-get) PACKAGER=apt-get ;;
    dnf) ;;
    *)
      fail "no supported package manager (apt-get or dnf) found"
      cat >&2 <<'EOF'
Install these manually, then re-run with the remaining steps:
  qemu (x86_64, KVM), libvirt daemon + client, virt-install, virt-viewer,
  OVMF/edk2 UEFI firmware with Secure Boot, swtpm, libvirt NSS module,
  xorriso, wimlib, curl, jq, libnotify, syncthing, flatpak, acl, udisks2
EOF
      exit 1 ;;
  esac
}

checkDistro() {
  DTYPE=unknown
  if [[ -r /etc/os-release ]]; then
    # shellcheck source=/dev/null
    DTYPE=$(. /etc/os-release && printf '%s' "${ID:-unknown}")
  fi
}

checkEscalationTool() {
  if ((EUID == 0)); then
    ESCALATION_TOOL=""
  elif command_exists sudo; then
    ESCALATION_TOOL=sudo
  elif command_exists doas; then
    ESCALATION_TOOL=doas
  else
    die "neither sudo nor doas found; run as root or install one of them"
  fi
}

checkSuperUser() {
  ((EUID == 0)) && return 0
  if id -nG "$ME" | grep -qwE 'wheel|sudo'; then
    return 0
  fi
  if ((DRY)); then
    warn "$ME is not in the 'wheel' or 'sudo' group (would stop here without --dry-run)"
  else
    die "$ME is not in the 'wheel' or 'sudo' group: administrator rights are required"
  fi
}

checkKVM() {
  if [[ -e /dev/kvm ]]; then
    already "/dev/kvm present (hardware virtualisation available)"
    return 0
  fi
  local n
  n=$(grep -cwE 'vmx|svm' /proc/cpuinfo 2>/dev/null || true)
  local msg="/dev/kvm is missing. Enable VT-x (Intel) / AMD-V (AMD) in your BIOS/UEFI setup, then reboot. CPU threads advertising vmx/svm: ${n:-0}"
  if ((DRY)); then warn "$msg"; else die "$msg"; fi
}

checkEnv() {
  checkArch
  checkPackageManager
  checkDistro
  checkEscalationTool
  checkSuperUser
  printf 'Host: %s, package manager: %s, escalation: %s, user: %s\n' \
    "$DTYPE" "$PACKAGER" "${ESCALATION_TOOL:-none (root)}" "$ME"
}

# --------------------------------------------------------------------------
# Packages
# --------------------------------------------------------------------------
DNF_PKGS=(@virtualization virt-viewer edk2-ovmf swtpm swtpm-tools libvirt-nss xorriso
          wimlib-utils curl jq libnotify syncthing flatpak acl udisks2 xdg-utils)
APT_PKGS=(qemu-system-x86 libvirt-daemon-system libvirt-clients virtinst virt-viewer
          virt-manager ovmf swtpm swtpm-tools dnsmasq-base libnss-libvirt xorriso wimtools
          curl jq libnotify-bin flatpak acl udisks2 xdg-utils ca-certificates)
ST_KEYRING=/etc/apt/keyrings/syncthing-archive-keyring.gpg
ST_SOURCE="deb [signed-by=$ST_KEYRING] https://apt.syncthing.net/ syncthing stable-v2"
ST_LIST=/etc/apt/sources.list.d/syncthing.list

missing_pkgs() {
  local p
  for p in "$@"; do
    case $PACKAGER in
      dnf)
        if [[ $p == @virtualization ]]; then
          rpm -q qemu-kvm libvirt-daemon-kvm virt-install >/dev/null 2>&1 || echo "$p"
        else
          rpm -q --whatprovides "$p" >/dev/null 2>&1 || echo "$p"
        fi ;;
      apt-get)
        dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' || echo "$p" ;;
    esac
  done
}

setupPackages() {
  header "Packages"
  local missing
  if [[ $PACKAGER == dnf ]]; then
    mapfile -t missing < <(missing_pkgs "${DNF_PKGS[@]}")
    if ((${#missing[@]} == 0)); then already "all packages installed"
    else doing "installing: ${missing[*]}"; priv dnf install -y "${missing[@]}"; fi
    return
  fi

  # Debian: Syncthing from its official repository (stable-v2 channel)
  if [[ -r $ST_LIST ]] && grep -qF "$ST_SOURCE" "$ST_LIST" && [[ -s $ST_KEYRING ]]; then
    already "Syncthing apt repository configured (stable-v2)"
  else
    doing "adding the Syncthing apt repository (stable-v2)"
    priv mkdir -p /etc/apt/keyrings
    priv curl -fsSL -o "$ST_KEYRING" https://syncthing.net/release-key.gpg
    printf '  %s$ echo "%s" | %stee %s%s\n' "$CYAN" "$ST_SOURCE" "${ESCALATION_TOOL:+$ESCALATION_TOOL }" "$ST_LIST" "$RC"
    if ((!DRY)); then
      printf '%s\n' "$ST_SOURCE" | as_root tee "$ST_LIST" >/dev/null
    fi
  fi
  mapfile -t missing < <(missing_pkgs "${APT_PKGS[@]}" syncthing)
  if ((${#missing[@]} == 0)); then
    already "all packages installed"
  else
    doing "installing: ${missing[*]}"
    priv apt-get update
    priv env DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}"
  fi
}

# --------------------------------------------------------------------------
# Groups, daemons, network
# --------------------------------------------------------------------------
in_group() { getent group "$1" | cut -d: -f4 | tr ',' '\n' | grep -qx "$ME"; }

setupGroups() {
  header "Groups"
  if ((EUID == 0)); then already "running as root: no group changes needed"; return; fi
  local g need=()
  for g in libvirt kvm; do
    if in_group "$g"; then already "$ME is in '$g'"
    elif getent group "$g" >/dev/null 2>&1 || ((DRY)); then need+=("$g")
    else warn "group '$g' does not exist yet (install the packages first)"; fi
  done
  if ((${#need[@]})); then
    doing "adding $ME to: ${need[*]}"
    priv usermod -aG "$(IFS=,; echo "${need[*]}")" "$ME"
    GROUPS_CHANGED=1
  fi
}
GROUPS_CHANGED=0

unit_exists() { systemctl list-unit-files "$1" --no-legend 2>/dev/null | grep -q .; }

setupDaemons() {
  header "libvirt daemons"
  local modular=(virtqemud virtnetworkd virtstoraged virtnodedevd virtsecretd virtinterfaced virtnwfilterd)
  if [[ $PACKAGER == dnf ]] && { unit_exists virtqemud.socket || ((DRY)); }; then
    local s todo=()
    for s in "${modular[@]}"; do
      if systemctl is-enabled -q "$s.socket" 2>/dev/null && systemctl is-active -q "$s.socket" 2>/dev/null; then
        :
      else
        todo+=("$s.socket")
      fi
    done
    if ((${#todo[@]} == 0)); then already "modular libvirt sockets enabled"
    else doing "enabling ${todo[*]}"; priv systemctl enable --now "${todo[@]}"; fi
  else
    if systemctl is-enabled -q libvirtd 2>/dev/null && systemctl is-active -q libvirtd 2>/dev/null; then
      already "libvirtd enabled and running"
    else
      doing "enabling libvirtd"; priv systemctl enable --now libvirtd
    fi
  fi
}

setupNetwork() {
  header "Default NAT network"
  local v=(virsh -c qemu:///system)
  local info
  info=$(as_root "${v[@]}" net-info default 2>/dev/null || true)
  if [[ -z $info && $DRY == 0 ]]; then
    warn "network 'default' not defined (is libvirt installed?)"; return
  fi
  if grep -qE '^Autostart:\s+yes' <<<"$info"; then already "'default' autostarts"
  else doing "autostart 'default'"; priv "${v[@]}" net-autostart default; fi
  if grep -qE '^Active:\s+yes' <<<"$info"; then already "'default' is active"
  else
    doing "starting 'default'"
    if ((!DRY)); then
      local out
      if ! out=$(as_root "${v[@]}" net-start default 2>&1); then
        grep -qi 'already active' <<<"$out" || warn "net-start default: $out"
      fi
    else
      priv "${v[@]}" net-start default
    fi
  fi
}

# --------------------------------------------------------------------------
# nsswitch: resolve VMs by name (libvirt = DHCP hostname, libvirt_guest = domain name)
# --------------------------------------------------------------------------
setupNsswitch() {
  header "VM name resolution (nsswitch)"
  local file=/etc/nsswitch.conf apply=""
  # Fedora manages nsswitch.conf with authselect: edits must go to the
  # user-nsswitch.conf overlay, or the next authselect run reverts them.
  if command_exists authselect && authselect current >/dev/null 2>&1; then
    file=/etc/authselect/user-nsswitch.conf
    apply=1
    if [[ ! -e $file ]]; then
      doing "creating $file from the current nsswitch.conf"
      priv cp /etc/nsswitch.conf "$file"
    fi
  fi
  if [[ -r $file ]] && grep -qE '^hosts:.*\blibvirt\b.*\blibvirt_guest\b' "$file"; then
    already "hosts: already has 'libvirt libvirt_guest' ($file)"
    return
  fi
  doing "adding 'libvirt libvirt_guest' to hosts: in $file (backup: $file.onedrive-linux.bak)"
  if [[ ! -e $file.onedrive-linux.bak ]]; then priv cp -a "$file" "$file.onedrive-linux.bak"; fi
  # drop any partial libvirt entries, then insert right after 'files'
  priv sed -i -E '/^hosts:/ { s/[[:space:]]+libvirt(_guest)?\b//g; s/\bfiles\b/files libvirt libvirt_guest/ }' "$file"
  if [[ -n $apply ]]; then priv authselect apply-changes; fi
}

# --------------------------------------------------------------------------
# Syncthing user service
# --------------------------------------------------------------------------
setupSyncthing() {
  header "Syncthing (user service)"
  if ((EUID == 0)); then warn "run as your normal user to enable the Syncthing user service"; return; fi
  if systemctl --user is-enabled -q syncthing.service 2>/dev/null &&
     systemctl --user is-active -q syncthing.service 2>/dev/null; then
    already "syncthing.service enabled and running"
  else
    doing "enabling syncthing.service for $ME"
    run systemctl --user enable --now syncthing.service
  fi
}

# --------------------------------------------------------------------------
# Self-test
# --------------------------------------------------------------------------
selfTest() {
  header "Self-test"
  local ok=0 bad=0
  t() { # t LABEL CMD...
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then printf '  %s✔%s %s\n' "$GREEN" "$RC" "$label"; ok=$((ok + 1))
    else printf '  %s✘%s %s\n' "$RED" "$RC" "$label"; bad=$((bad + 1)); fi
  }
  t "/dev/kvm exists" test -e /dev/kvm
  t "/dev/kvm usable by $ME (needs re-login after group change)" test -r /dev/kvm -a -w /dev/kvm
  t "virsh/virt-install/virt-viewer installed" command_exists virsh virt-install virt-viewer
  t "libvirt reachable as $ME (qemu:///system)" virsh -c qemu:///system uri
  t "'default' network active" sh -c 'virsh -c qemu:///system net-info default | grep -qE "^Active:\s+yes"'
  t "UEFI Secure Boot firmware present" sh -c 'ls /usr/share/edk2/ovmf/OVMF_CODE.secboot.fd /usr/share/OVMF/OVMF_CODE_4M.ms.fd /usr/share/OVMF/OVMF_CODE_4M.secboot.fd /usr/share/edk2/ovmf/OVMF_CODE_4M.secboot.qcow2 2>/dev/null | grep -q .'
  t "swtpm (TPM 2.0 emulator) installed" command_exists swtpm
  t "xorriso + wiminfo installed" command_exists xorriso wiminfo
  t "curl, jq, notify-send installed" command_exists curl jq notify-send
  t "syncthing installed" command_exists syncthing
  t "syncthing user service active" systemctl --user is-active -q syncthing.service
  t "flatpak installed" command_exists flatpak
  printf '  %d passed, %d failed\n' "$ok" "$bad"
  if ((GROUPS_CHANGED)); then
    printf '\n%sGroup membership changed:%s log out and back in (or run: newgrp libvirt) before using virsh as %s.\n' "$YELLOW" "$RC" "$ME"
  fi
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
full_setup() {
  checkKVM
  setupPackages
  setupGroups
  setupDaemons
  setupNetwork
  setupNsswitch
  setupSyncthing
  selfTest
}

menu() {
  cat <<EOF

${BOLD}onedrive-linux host setup${RC}
  1) Full setup (recommended)
  2) Packages only
  3) Groups + libvirt daemons + default network
  4) VM name resolution (nsswitch)
  5) Syncthing user service
  6) Self-test only
  0) Quit
EOF
  local choice
  read -rp "Choice [1]: " choice
  case ${choice:-1} in
    1) full_setup ;;
    2) setupPackages ;;
    3) setupGroups; setupDaemons; setupNetwork; selfTest ;;
    4) setupNsswitch ;;
    5) setupSyncthing ;;
    6) selfTest ;;
    0) exit 0 ;;
    *) die "invalid choice: $choice" ;;
  esac
}

while (($#)); do
  case $1 in
    -y | --yes) YES=1 ;;
    -n | --dry-run) DRY=1 ;;
    --pm) PM_FORCE=${2:-}; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

((DRY)) && printf '%s(dry run: nothing will be changed)%s\n' "$YELLOW" "$RC"
checkEnv
if ((YES)); then
  full_setup
elif [[ -t 0 ]]; then
  menu
else
  die "not running in a terminal: pass --yes for the full setup"
fi
