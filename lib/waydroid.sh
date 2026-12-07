# shellcheck shell=bash
# shellcheck disable=SC2034  # globals used by the sourcing scripts
# lib/waydroid.sh: shared helpers for the optional Waydroid (Android) commands.
# Sourced after lib/common.sh by onedrive-android, onedrive-android-stop and
# onedrive-status.

# Root helper installed by scripts/install-waydroid.sh. It is root-owned, so
# it can be allowed in sudoers (install-waydroid.sh --passwordless) without
# letting the user run anything else as root.
WD_HELPER=${ODL_WD_HELPER:-/usr/local/libexec/onedrive-linux/waydroid-helper}
WD_CFG=${ODL_WD_CFG:-/var/lib/waydroid/waydroid.cfg}
WD_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/waydroid"
WD_SHARE_TARGET="$WD_DATA/data/media/0/OneDrive"
WD_RUN="${XDG_RUNTIME_DIR:-/tmp}/onedrive-android"

wd_installed()   { command -v waydroid >/dev/null 2>&1; }
wd_initialized() { [[ -r $WD_CFG ]]; }

# wd_status_field NAME: value of one "Name:\tvalue" line of `waydroid status`
wd_status_field() {
  waydroid status 2>/dev/null | awk -F':[[:space:]]*' -v k="$1" '$1 == k { print $2; exit }'
}
wd_session_running() { [[ $(wd_status_field Session) == RUNNING ]]; }
wd_container_active() { systemctl is-active -q waydroid-container 2>/dev/null; }

# wd_share_mounted: the OneDrive share is a mount point inside Android storage.
# The parent directory belongs to Android users, so ask the helper if we
# cannot look ourselves.
wd_share_mounted() {
  if mountpoint -q "$WD_SHARE_TARGET" 2>/dev/null; then return 0; fi
  findmnt -rn --target "$WD_SHARE_TARGET" -o TARGET 2>/dev/null | grep -qxF "$WD_SHARE_TARGET"
}

# wd_session_type: wayland | x11 | other
wd_session_type() {
  case ${XDG_SESSION_TYPE:-} in
    wayland) echo wayland ;;
    x11) echo x11 ;;
    *)
      if [[ -n ${WAYLAND_DISPLAY:-} ]]; then echo wayland
      elif [[ -n ${DISPLAY:-} ]]; then echo x11
      else echo other; fi ;;
  esac
}

# wd_root CMD...: run the root helper. Passwordless sudo rule → no prompt;
# terminal → sudo asks; desktop launcher → pkexec (graphical prompt).
wd_root() {
  [[ -x $WD_HELPER ]] || die "$WD_HELPER is missing: run scripts/install-waydroid.sh (from ~/.local/share/onedrive-linux)"
  if ((EUID == 0)); then "$WD_HELPER" "$@"
  elif sudo -n "$WD_HELPER" --check >/dev/null 2>&1; then sudo -n "$WD_HELPER" "$@"
  elif [[ -t 0 ]]; then sudo "$WD_HELPER" "$@"
  elif command -v pkexec >/dev/null 2>&1; then pkexec "$WD_HELPER" "$@"
  else die "administrator rights needed: run '$PROG' in a terminal, or re-run install-waydroid.sh --passwordless"
  fi
}

# wd_need_ready: Waydroid installed and initialised, else a clear message.
wd_need_ready() {
  wd_installed || die "Waydroid is not installed (optional). Install it with: ~/.local/share/onedrive-linux/scripts/install-waydroid.sh"
  wd_initialized || die "Waydroid is installed but not initialised: run install-waydroid.sh again (it runs 'waydroid init')"
}
