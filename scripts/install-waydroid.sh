#!/usr/bin/env bash
# scripts/install-waydroid.sh: OPTIONAL Android apps on the Linux host
# (Waydroid), with ~/OneDrive shared into Android storage. Never installed
# implicitly: install.sh asks (default No) or takes --with-waydroid.
#
# Flow adapted from ChrisTitusTech/linutil (MIT),
# core/tabs/applications-setup/waydroid-setup.sh: checkEnv → GPU check →
# install per package manager → waydroid init, with idempotent
# command_exists checks. NOT reproduced from it: piping repo.waydro.id into
# a root shell (we download it, show its SHA-256, then run it), the
# anbox-modules DKMS build (current kernels ship binder; Waydroid loads it
# itself and uses memfd instead of ashmem), and the hard stop on any NVIDIA
# GPU (Waydroid skips NVIDIA render nodes and falls back to software
# rendering on its own). See NOTICE.
set -euo pipefail

SELF=$(readlink -f "${BASH_SOURCE[0]}")
ROOT_DIR=$(cd "${SELF%/*}/.." && pwd)
# shellcheck source=../lib/setup-common.sh
source "$ROOT_DIR/lib/setup-common.sh"

WD_CFG=/var/lib/waydroid/waydroid.cfg
HELPER_SRC="$ROOT_DIR/scripts/waydroid-helper"
HELPER=/usr/local/libexec/onedrive-linux/waydroid-helper
SUDOERS=/etc/sudoers.d/onedrive-linux-waydroid
APP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
LAUNCHERS=(onedrive-android.desktop onedrive-android-stop.desktop)
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/onedrive-linux"
STATE="$STATE_DIR/waydroid.state"
ODL_CONF=${ONEDRIVE_LINUX_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/onedrive-linux.conf}
REPO_URL=https://repo.waydro.id
REPO_LIST=/etc/apt/sources.list.d/waydroid.list
REPO_KEY=/usr/share/keyrings/waydroid.gpg
BACKPORTS_FILE=/etc/apt/sources.list.d/onedrive-linux-trixie-backports.sources

SYSTEM_TYPE="" REINIT=0 SOFT=0 PIN=0 SHARE=1 AUTOSTART=0 FREE_RAM=0
PASSWORDLESS=0 UNINSTALL=0 PURGE=0

usage() {
  cat <<EOF
Usage: install-waydroid.sh [options]

Optional: run Android apps on this computer with Waydroid (~2 GB RAM while
running, nothing when stopped). Starts on demand with 'oda' (onedrive-android),
stops with 'odax'. ~/OneDrive appears in Android as Internal storage/OneDrive.

Android image (waydroid init -s ...):
  (default)            VANILLA: no Google apps
  --gapps              GAPPS: Google Play (needs the Play certification steps
                       printed at the end; Play Integrity apps may still refuse)
  --foss               FOSS: F-Droid-style open-source apps
  --reinit             re-initialise (waydroid init -f), e.g. to switch image

Graphics (Waydroid picks the GPU itself and skips NVIDIA render nodes;
NVIDIA-only machines fall back to software rendering automatically):
  --pin-gpu            write drm_device = the Intel/AMD render node (hybrid
                       laptops: deterministic choice)
  --software-render    force SwiftShader software rendering (debugging)

Other:
  --no-share           do not mount ~/OneDrive into Android (ANDROID_SHARE=0)
  --autostart          start waydroid-container at boot (default: on demand)
  --free-ram-on-close  suspend_action = stop: closing the window stops Android
                       (default 'freeze' keeps its RAM)
  --passwordless       allow oda/odax to run their root helper without a
                       password (a sudoers rule for that one file only)
  --uninstall          remove Waydroid (asks before deleting Android data)
  --purge              with --uninstall: delete Android data without asking
  -y, --yes            do not ask for confirmation
  -n, --dry-run        show what would be done, change nothing
  --pm apt|dnf         force the package manager
  -h, --help           show this help

Testing the per-distro paths: ODL_OS_RELEASE=FILE install-waydroid.sh --dry-run
EOF
}

# --------------------------------------------------------------------------
# State (what this script added, so --uninstall removes only that)
# --------------------------------------------------------------------------
state_has() { [[ -r $STATE ]] && grep -qxF "$1" "$STATE"; }
state_add() {
  ((DRY)) && return 0
  state_has "$1" && return 0
  mkdir -p "$STATE_DIR"
  printf '%s\n' "$1" >>"$STATE"
}

confirm() { # confirm QUESTION: --yes → yes; no terminal → no
  local a
  ((YES)) && return 0
  [[ -t 0 ]] || return 1
  read -rp "$1 [y/N] " a
  [[ $a == [yY]* ]]
}

# ini helpers for /var/lib/waydroid/waydroid.cfg (same parser as Waydroid)
cfg_get() {
  [[ -r $WD_CFG ]] || return 0
  python3 -I -c 'import configparser,sys
c=configparser.ConfigParser(); c.read(sys.argv[1])
print(c.get(sys.argv[2], sys.argv[3], fallback=""))' "$WD_CFG" "$1" "$2"
}
cfg_set() {
  printf '  %s$ set [%s] %s = %s in %s%s\n' "$CYAN" "$1" "$2" "$3" "$WD_CFG" "$RC"
  ((DRY)) && return 0
  as_root python3 -I -c 'import configparser,sys
p,s,k,v=sys.argv[1:]; c=configparser.ConfigParser(); c.read(p)
c.has_section(s) or c.add_section(s); c[s][k]=v
f=open(p,"w"); c.write(f); f.close()' "$WD_CFG" "$1" "$2" "$3"
}

conf_set_user() { # KEY VALUE in ~/.config/onedrive-linux.conf
  local key=$1 val=$2 tmp
  printf '  %s$ set %s=%s in %s%s\n' "$CYAN" "$key" "$val" "$ODL_CONF" "$RC"
  ((DRY)) && return 0
  mkdir -p "$(dirname "$ODL_CONF")"
  [[ -e $ODL_CONF ]] || install -m 0600 /dev/null "$ODL_CONF"
  tmp=$(mktemp "$ODL_CONF.XXXXXX")
  awk -v k="$key" -v v="$val" 'BEGIN { re = "^[[:space:]]*" k "="; done = 0 }
    $0 ~ re { print k "=" v; done = 1; next } { print }
    END { if (!done) print k "=" v }' "$ODL_CONF" >"$tmp"
  chmod 0600 "$tmp"
  mv "$tmp" "$ODL_CONF"
}

# --------------------------------------------------------------------------
# Checks
# --------------------------------------------------------------------------
checkSession() {
  header "Graphical session"
  case ${XDG_SESSION_TYPE:-} in
    wayland) already "Wayland session: Android runs as a normal window (multi-window mode possible)" ;;
    x11) already "X11 session: Android will run inside a nested 'cage' window (full UI only)" ;;
    *) warn "no graphical session detected (XDG_SESSION_TYPE='${XDG_SESSION_TYPE:-}'): installing is fine, run 'oda' from your desktop" ;;
  esac
}

checkBinder() {
  header "Kernel: binder"
  # Waydroid itself loads binder_linux and mounts binderfs when the container
  # starts (tools/helpers/drivers.py): we only check that it can.
  if modinfo binder_linux >/dev/null 2>&1; then
    already "binder_linux module available (Waydroid loads it on start)"
  elif grep -qw binder /proc/filesystems 2>/dev/null; then
    already "binder(fs) built into the kernel"
  else
    local msg="this kernel has no binder support (no binder_linux module, no binder in /proc/filesystems). Waydroid cannot run on it: use your distribution's standard kernel. Nothing was built or changed."
    if ((DRY)); then warn "$msg (would stop here without --dry-run)"; else die "$msg"; fi
  fi
  if modinfo ashmem_linux >/dev/null 2>&1 || [[ -e /dev/ashmem ]]; then
    already "ashmem available (optional)"
  else
    already "no ashmem: fine, current Waydroid images use memfd"
  fi
}

GPU_NODE="" GPU_PIN="" GPU_NVIDIA=0
SYSFS_DRM=${ODL_SYSFS_DRM:-/sys/class/drm} # overridable for tests
render_driver() { sed -n 's/^DRIVER=//p' "$SYSFS_DRM/$1/device/uevent" 2>/dev/null; }
checkGPU() {
  header "GPU"
  local n d dev
  for n in "$SYSFS_DRM"/renderD*; do
    [[ -e $n ]] || continue
    dev=${n##*/}
    d=$(render_driver "$dev")
    printf '  /dev/dri/%s: %s\n' "$dev" "${d:-unknown driver}"
    if [[ $d == nvidia ]]; then GPU_NVIDIA=1; continue; fi
    [[ -z $GPU_NODE ]] && GPU_NODE=/dev/dri/$dev
    if [[ -z $GPU_PIN && $d =~ ^(i915|xe|amdgpu)$ ]]; then GPU_PIN=/dev/dri/$dev; fi
  done
  if [[ -n $GPU_NODE ]]; then
    if ((GPU_NVIDIA)); then
      already "hybrid GPU: Waydroid skips the NVIDIA node and uses $GPU_NODE (pin it with --pin-gpu)"
    else
      already "hardware rendering on $GPU_NODE"
    fi
  elif ((GPU_NVIDIA)); then
    warn "NVIDIA only: Waydroid falls back to software rendering (slow but works, nothing to configure)"
  else
    warn "no GPU render node found: Waydroid will use software rendering (slow)"
  fi
}

# --------------------------------------------------------------------------
# Packages
# --------------------------------------------------------------------------
pkg_installed() {
  case $PACKAGER in
    dnf) rpm -q "$1" >/dev/null 2>&1 ;;
    apt-get) dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed' ;;
  esac
}

# debian_mode: official | backports | repo
debian_mode() {
  local major=${DVERSION%%.*}
  case $DTYPE in
    debian)
      if [[ $DCODENAME == trixie || $major == 13 ]]; then echo backports
      elif [[ $major =~ ^[0-9]+$ ]] && ((major >= 14)); then echo official
      elif [[ $DCODENAME == forky || $DCODENAME == sid || ( -z $major && -z $DCODENAME ) ]]; then echo official
      else echo repo; fi ;;
    ubuntu)
      if [[ $(printf '%s\n26.10\n' "${DVERSION:-0}" | sort -V | head -n1) == 26.10 ]]; then echo official
      else echo repo; fi ;;
    *) echo repo ;; # derivatives: the repo script maps them to their upstream codename
  esac
}

backports_enabled() {
  grep -rqsE '(^|[[:space:]])trixie-backports([[:space:]]|$)' /etc/apt/sources.list /etc/apt/sources.list.d/
}

setupWaydroidRepo() {
  if [[ -s $REPO_LIST && -s $REPO_KEY ]]; then
    already "Waydroid apt repository configured ($REPO_LIST)"
    return
  fi
  local need=() p
  for p in curl ca-certificates; do pkg_installed "$p" || need+=("$p"); done
  if ((${#need[@]})); then
    doing "installing ${need[*]}"
    priv apt-get update
    priv env DEBIAN_FRONTEND=noninteractive apt-get install -y "${need[@]}"
  fi
  doing "adding the Waydroid apt repository (repo.waydro.id script, downloaded and checked, not piped)"
  local tmpd script code
  tmpd=$(mktemp -d)
  script="$tmpd/waydroid-repo.sh"
  printf '  %s$ curl -fsSL --proto =https --tlsv1.2 -o %s %s%s\n' "$CYAN" "$script" "$REPO_URL" "$RC"
  if ((DRY)); then
    printf '  (then: show its SHA-256, run it as root; if it cannot detect the release: run it again with "%s")\n' \
      "${DCODENAME:-<codename>}"
    rm -rf "$tmpd"
    return
  fi
  curl -fsSL --proto =https --tlsv1.2 -o "$script" "$REPO_URL" || { rm -rf "$tmpd"; die "download of $REPO_URL failed"; }
  printf '  script: %s\n  sha256: %s\n' "$script" "$(sha256sum "$script" | cut -d' ' -f1)"
  printf '  It adds %s and %s, then runs apt update.\n' "$REPO_KEY" "$REPO_LIST"
  if ! ((YES)) && [[ -t 0 ]]; then
    confirm "Run this script as root? (inspect it first: less $script)" || { rm -rf "$tmpd"; die "cancelled"; }
  fi
  # The docs' '-s <DISTRO>' is bash's own flag for 'curl | sudo bash -s DISTRO':
  # with a file, the codename is simply the first argument.
  if ! as_root bash "$script"; then
    code=$DCODENAME
    [[ -n $code ]] || { rm -rf "$tmpd"; die "the repo script could not detect your release and VERSION_CODENAME is empty"; }
    warn "auto-detection failed: retrying with '$code'"
    as_root bash "$script" "$code" || { rm -rf "$tmpd"; die "the Waydroid repository does not support '$code'"; }
  fi
  rm -rf "$tmpd"
  state_add repo:waydroid
}

setupBackports() {
  if backports_enabled; then
    already "trixie-backports enabled"
    return
  fi
  doing "enabling trixie-backports ($BACKPORTS_FILE)"
  local body
  body=$'Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie-backports\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n'
  printf '  %s$ write %s:%s\n' "$CYAN" "$BACKPORTS_FILE" "$RC"
  printf '%s' "$body" | sed 's/^/      /'
  ((DRY)) || printf '%s' "$body" | as_root tee "$BACKPORTS_FILE" >/dev/null
  state_add repo:backports
}

setupPackages() {
  header "Packages"
  local extra=(cage bindfs) p missing=()
  if [[ $PACKAGER == dnf ]]; then
    for p in waydroid "${extra[@]}"; do pkg_installed "$p" || missing+=("$p"); done
    if ((${#missing[@]} == 0)); then already "waydroid, cage, bindfs installed"; return; fi
    if [[ -e /run/ostree-booted ]]; then
      doing "layering ${missing[*]} (rpm-ostree)"
      priv rpm-ostree install --idempotent "${missing[@]}"
      for p in "${missing[@]}"; do state_add "pkg:$p"; done
      printf '%sReboot to apply the new deployment, then run this script again.%s\n' "$YELLOW" "$RC"
      ((DRY)) || exit 0
      return
    fi
    doing "installing ${missing[*]}"
    priv dnf install -y "${missing[@]}"
    for p in "${missing[@]}"; do state_add "pkg:$p"; done
    return
  fi

  local mode
  mode=$(debian_mode)
  printf '  %s %s (%s): %s\n' "$DTYPE" "${DVERSION:-?}" "${DCODENAME:-?}" \
    "$(case $mode in official) echo "waydroid from the official repository" ;;
       backports) echo "waydroid from trixie-backports" ;;
       repo) echo "waydroid from the Waydroid repository (repo.waydro.id)" ;; esac)"
  for p in waydroid "${extra[@]}"; do pkg_installed "$p" || missing+=("$p"); done
  if ((${#missing[@]} == 0)); then already "waydroid, cage, bindfs installed"; return; fi
  case $mode in
    backports) setupBackports ;;
    repo) pkg_installed waydroid || setupWaydroidRepo ;;
  esac
  doing "installing ${missing[*]}"
  priv apt-get update
  local others=()
  for p in "${missing[@]}"; do [[ $p == waydroid ]] || others+=("$p"); done
  if [[ " ${missing[*]} " == *" waydroid "* ]]; then
    if [[ $mode == backports ]]; then
      priv env DEBIAN_FRONTEND=noninteractive apt-get install -y -t trixie-backports waydroid
    else
      priv env DEBIAN_FRONTEND=noninteractive apt-get install -y waydroid
    fi
  fi
  if ((${#others[@]})); then priv env DEBIAN_FRONTEND=noninteractive apt-get install -y "${others[@]}"; fi
  for p in "${missing[@]}"; do state_add "pkg:$p"; done
}

# --------------------------------------------------------------------------
# Init + configuration
# --------------------------------------------------------------------------
current_system_type() { # from the OTA URL, e.g. .../GAPPS.json
  local ota
  ota=$(cfg_get waydroid system_ota)
  [[ $ota =~ (VANILLA|GAPPS|FOSS) ]] && printf '%s' "${BASH_REMATCH[1]}"
}

setupInit() {
  header "Android image (waydroid init)"
  local args=(waydroid init) want=${SYSTEM_TYPE:-VANILLA} cur
  [[ -n $SYSTEM_TYPE ]] && args+=(-s "$SYSTEM_TYPE")
  if [[ -r $WD_CFG ]] && ((!REINIT)); then
    cur=$(current_system_type)
    already "already initialised${cur:+ ($cur)}"
    if [[ -n $SYSTEM_TYPE && -n $cur && $cur != "$SYSTEM_TYPE" ]]; then
      warn "you asked for $SYSTEM_TYPE but the installed image is $cur: add --reinit to switch (apps and their data are kept in ~/.local/share/waydroid)"
    fi
    return
  fi
  ((REINIT)) && args+=(-f)
  doing "downloading and installing the $want Android image (about 1 GB)"
  priv "${args[@]}"
}

setupConfig() {
  header "Waydroid configuration"
  local changed=0
  if ((PIN)); then
    if [[ -z $GPU_PIN ]]; then
      warn "--pin-gpu: no Intel (i915/xe) or AMD (amdgpu) render node found; nothing pinned"
    elif [[ $(cfg_get waydroid drm_device) == "$GPU_PIN" ]]; then
      already "drm_device = $GPU_PIN"
    else
      doing "pinning drm_device = $GPU_PIN"
      cfg_set waydroid drm_device "$GPU_PIN"; changed=1
    fi
  fi
  if ((SOFT)); then
    if [[ $(cfg_get properties ro.hardware.egl) == swiftshader ]]; then
      already "software rendering forced (swiftshader)"
    else
      doing "forcing software rendering (ro.hardware.gralloc=default, ro.hardware.egl=swiftshader)"
      cfg_set properties ro.hardware.gralloc default
      cfg_set properties ro.hardware.egl swiftshader; changed=1
    fi
  fi
  if ((FREE_RAM)); then
    if [[ $(cfg_get waydroid suspend_action) == stop ]]; then already "suspend_action = stop"
    else doing "suspend_action = stop (closing the window stops Android)"; cfg_set waydroid suspend_action stop; changed=1; fi
  fi
  if ((changed)); then
    doing "regenerating Android properties"
    priv waydroid upgrade -o
  elif ((!PIN && !SOFT && !FREE_RAM)); then
    already "defaults kept (GPU chosen by Waydroid, suspend_action=freeze)"
  fi
}

setupService() {
  header "waydroid-container service"
  if ((AUTOSTART)); then
    if systemctl is-enabled -q waydroid-container 2>/dev/null; then already "starts at boot (--autostart)"
    else doing "enabling at boot (--autostart)"; priv systemctl enable waydroid-container; fi
  else
    if systemctl is-enabled -q waydroid-container 2>/dev/null; then
      doing "disabling start at boot (oda starts it on demand; saves RAM; --autostart to keep it)"
      priv systemctl disable waydroid-container
    else
      already "not started at boot (oda starts it on demand)"
    fi
  fi
}

setupHelper() {
  header "Root helper for oda / odax"
  if [[ -x $HELPER ]] && cmp -s "$HELPER_SRC" "$HELPER"; then
    already "$HELPER up to date"
  else
    doing "installing $HELPER (root-owned)"
    priv install -D -o root -g root -m 0755 "$HELPER_SRC" "$HELPER"
  fi
  if ((PASSWORDLESS)); then
    local rule="$ME ALL=(root) NOPASSWD: $HELPER"
    if [[ -r $SUDOERS ]] && grep -qxF "$rule" "$SUDOERS" 2>/dev/null; then
      already "passwordless rule present ($SUDOERS)"
    else
      doing "adding $SUDOERS: $rule"
      if ((!DRY)); then
        local tmp
        tmp=$(mktemp)
        printf '# onedrive-linux: oda/odax may run their root helper without a password\n%s\n' "$rule" >"$tmp"
        as_root visudo -cf "$tmp" >/dev/null || { rm -f "$tmp"; die "sudoers rule failed validation"; }
        as_root install -o root -g root -m 0440 "$tmp" "$SUDOERS"
        rm -f "$tmp"
      fi
    fi
  fi
}

setupFirewall() {
  header "Firewall (Android network)"
  local did=0
  if command_exists firewall-cmd && as_root firewall-cmd --state >/dev/null 2>&1; then
    if as_root firewall-cmd --permanent --zone=trusted --query-interface=waydroid0 >/dev/null 2>&1; then
      already "firewalld: waydroid0 in zone 'trusted'"
    else
      doing "firewalld: waydroid0 → zone 'trusted'"
      priv firewall-cmd --zone=trusted --add-interface=waydroid0 --permanent
      priv firewall-cmd --reload
      state_add fw:firewalld
    fi
    did=1
  fi
  if command_exists ufw && as_root ufw status 2>/dev/null | grep -q '^Status: active'; then
    # Scoped to waydroid0 (the docs open 53/67 and all forwarding on every
    # interface; this gives Android the same DNS, DHCP and routing).
    local st
    st=$(as_root ufw status 2>/dev/null)
    if grep -q 'on waydroid0' <<<"$st"; then
      already "ufw: rules for waydroid0 present"
    else
      doing "ufw: allow DNS/DHCP from waydroid0 and routing through it"
      priv ufw allow in on waydroid0 to any port 53
      priv ufw allow in on waydroid0 to any port 67 proto udp
      priv ufw route allow in on waydroid0
      priv ufw route allow out on waydroid0
      state_add fw:ufw
    fi
    did=1
  fi
  if ((!did)) && command_exists iptables && as_root iptables -S FORWARD 2>/dev/null | grep -qx -- '-P FORWARD DROP'; then
    warn "iptables FORWARD policy is DROP (often set by Docker): Android will have no internet."
    printf '  Fix (not persistent across reboots): %s iptables -P FORWARD ACCEPT\n' "${ESCALATION_TOOL:-}"
    if ((!DRY && !YES)) && [[ -t 0 ]] && confirm "Run it now?"; then
      priv iptables -P FORWARD ACCEPT
    fi
    did=1
  fi
  ((did)) || already "no active firewalld/ufw and FORWARD not DROP: nothing to open"
}

installLaunchers() {
  header "Launchers"
  local f
  run mkdir -p "$APP_DIR"
  for f in "${LAUNCHERS[@]}"; do
    printf '  %s$ install %s → %s%s\n' "$CYAN" "$f" "$APP_DIR/$f" "$RC"
    ((DRY)) || sed "s|@HOME@|$HOME|g" "$ROOT_DIR/desktop/$f" >"$APP_DIR/$f"
  done
  if ((SHARE)); then
    already "OneDrive share on (Android: Internal storage/OneDrive)"
  else
    conf_set_user ANDROID_SHARE 0
  fi
}

selfTest() {
  header "Self-test"
  local ok=0 bad=0 started=0
  t() {
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then printf '  %s✔%s %s\n' "$GREEN" "$RC" "$label"; ok=$((ok + 1))
    else printf '  %s✘%s %s\n' "$RED" "$RC" "$label"; bad=$((bad + 1)); fi
  }
  t "waydroid installed" command_exists waydroid
  t "cage installed (X11 sessions)" command_exists cage
  t "bindfs installed (OneDrive share)" command_exists bindfs
  t "binder available" sh -c 'modinfo binder_linux || grep -qw binder /proc/filesystems'
  t "initialised ($WD_CFG)" test -r "$WD_CFG"
  t "root helper installed" test -x "$HELPER"
  if ((DRY)); then printf '  (network check skipped in --dry-run)\n'
  elif command_exists waydroid; then
    if ! systemctl is-active -q waydroid-container 2>/dev/null; then
      as_root systemctl start waydroid-container >/dev/null 2>&1 && started=1
      sleep 3
    fi
    t "waydroid0 bridge has an address" sh -c 'ip -4 -o addr show dev waydroid0 | grep -q inet'
    if command_exists virsh && virsh -c qemu:///system net-info default 2>/dev/null | grep -qE '^Active:\s+yes'; then
      t "virbr0 (libvirt default network) still has its address" sh -c 'ip -4 -o addr show dev virbr0 | grep -q inet'
      # shellcheck disable=SC2016  # expanded by the inner sh
      t "waydroid0 and virbr0 use different subnets" sh -c \
        'a=$(ip -4 -o addr show dev waydroid0 | awk "{print \$4}" | cut -d. -f1-3)
         b=$(ip -4 -o addr show dev virbr0 | awk "{print \$4}" | cut -d. -f1-3)
         [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ]'
    fi
    ((started)) && as_root systemctl stop waydroid-container >/dev/null 2>&1
  fi
  printf '  %d passed, %d failed\n' "$ok" "$bad"
}

printGapps() {
  [[ $SYSTEM_TYPE == GAPPS || $(current_system_type) == GAPPS ]] || return 0
  cat <<EOF

${BOLD}Google Play certification${RC} (GAPPS image):
  1. Start Android once (oda), then get the device ID:
       sudo waydroid shell -- sh -c "sqlite3 /data/data/*/*/gservices.db 'select value from main where name = \\"android_id\\";'"
  2. Register that number at https://www.google.com/android/uncertified
  3. Wait a few minutes, then: waydroid session stop  (or odax), and oda again.
  Apps that check Play Integrity (banking, some DRM) may still refuse to run.
EOF
}

# --------------------------------------------------------------------------
# Uninstall (docs.waydro.id reinstall procedure)
# --------------------------------------------------------------------------
doUninstall() {
  header "Stopping Android"
  local media="$HOME/.local/share/waydroid/data/media/0/OneDrive"
  if mountpoint -q "$media" 2>/dev/null || findmnt -rn -o TARGET 2>/dev/null | grep -qxF "$media"; then
    if [[ -x $HELPER ]]; then priv "$HELPER" share-umount; else priv umount "$media"; fi
  fi
  if command_exists waydroid; then
    run waydroid session stop || true
    priv systemctl stop waydroid-container || true
    priv systemctl disable waydroid-container || true
  fi

  header "Packages"
  local pkgs=(waydroid) p
  if [[ -r $STATE ]]; then
    while read -r p; do [[ $p == pkg:* && $p != pkg:waydroid ]] && pkgs+=("${p#pkg:}"); done <"$STATE"
  fi
  local present=()
  for p in "${pkgs[@]}"; do pkg_installed "$p" && present+=("$p"); done
  if ((${#present[@]})); then
    doing "removing ${present[*]}"
    case $PACKAGER in
      dnf) if [[ -e /run/ostree-booted ]]; then priv rpm-ostree uninstall "${present[@]}"
           else priv dnf remove -y "${present[@]}"; fi ;;
      apt-get) priv apt-get remove -y "${present[@]}" ;;
    esac
  else
    already "no packages to remove"
  fi
  if state_has repo:waydroid; then
    doing "removing the Waydroid apt repository"
    priv rm -f "$REPO_LIST" "$REPO_KEY"
  fi
  state_has repo:backports && printf '  trixie-backports stays enabled (%s): other packages may use it.\n' "$BACKPORTS_FILE"

  header "Firewall"
  if state_has fw:firewalld; then
    priv firewall-cmd --zone=trusted --remove-interface=waydroid0 --permanent || true
    priv firewall-cmd --reload || true
  fi
  if state_has fw:ufw; then
    priv ufw delete allow in on waydroid0 to any port 53 || true
    priv ufw delete allow in on waydroid0 to any port 67 proto udp || true
    priv ufw route delete allow in on waydroid0 || true
    priv ufw route delete allow out on waydroid0 || true
  fi
  state_has fw:firewalld || state_has fw:ufw || already "no firewall rules were added"

  header "onedrive-linux pieces"
  [[ -e $HELPER ]] && priv rm -f "$HELPER"
  [[ -e $SUDOERS ]] && priv rm -f "$SUDOERS"
  local f
  for f in "${LAUNCHERS[@]}"; do [[ -e $APP_DIR/$f ]] && run rm -f "$APP_DIR/$f"; done

  header "Android data"
  local dirs=(/var/lib/waydroid "$HOME/.local/share/waydroid")
  printf '  %s\n' "${dirs[@]}" "$APP_DIR/waydroid*.desktop"
  if ((PURGE)) || { ((!YES)) && [[ -t 0 ]] && confirm "Delete all Android apps and data listed above?"; }; then
    # never delete through a mount that is still attached (it would delete ~/OneDrive files)
    if findmnt -rn -o TARGET 2>/dev/null | grep -q "^$HOME/.local/share/waydroid/"; then
      die "something is still mounted under ~/.local/share/waydroid: unmount it first (odax)"
    fi
    priv rm -rf --one-file-system "${dirs[@]}"
    run find "$APP_DIR" -maxdepth 1 -name 'waydroid*.desktop' -delete
  else
    already "Android data kept (delete later with --uninstall --purge)"
  fi
  ((DRY)) || rm -f "$STATE"
  printf '\n%sWaydroid removed. A reboot is recommended.%s\n' "$BOLD" "$RC"
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
while (($#)); do
  case $1 in
    --gapps) SYSTEM_TYPE=GAPPS ;;
    --foss) SYSTEM_TYPE=FOSS ;;
    --reinit) REINIT=1 ;;
    --software-render) SOFT=1 ;;
    --pin-gpu) PIN=1 ;;
    --no-share) SHARE=0 ;;
    --autostart) AUTOSTART=1 ;;
    --free-ram-on-close) FREE_RAM=1 ;;
    --passwordless) PASSWORDLESS=1 ;;
    --uninstall) UNINSTALL=1 ;;
    --purge) PURGE=1 ;;
    -y | --yes) YES=1 ;;
    -n | --dry-run) DRY=1 ;;
    --pm) PM_FORCE=${2:-}; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done
((PURGE && !UNINSTALL)) && die "--purge only goes with --uninstall"

((DRY)) && printf '%s(dry run: nothing will be changed)%s\n' "$YELLOW" "$RC"
checkEnv
((EUID == 0)) && warn "running as root: the launchers and the OneDrive share are set up for root; run as your normal user instead"

if ((UNINSTALL)); then
  ((DRY || YES)) || confirm "Remove Waydroid?" || exit 0
  doUninstall
  exit 0
fi

cat <<EOF
Waydroid (optional): Android apps in a window, ~2 GB RAM while running.
Image: ${SYSTEM_TYPE:-VANILLA}. Worth it for Android-only apps; not needed
for OneDrive itself (the Windows VM syncs), and banking apps often refuse it.
EOF
((DRY || YES)) || confirm "Install Waydroid now?" || exit 0

checkSession
checkBinder
checkGPU
setupPackages
setupInit
setupConfig
setupService
setupHelper
setupFirewall
installLaunchers
selfTest
printGapps
cat <<EOF

Start Android: ${BOLD}oda${RC} (onedrive-android)   stop: ${BOLD}odax${RC}   status: odst
Install an app: waydroid app install /path/to/app.apk
EOF
