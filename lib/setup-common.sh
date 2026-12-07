# shellcheck shell=bash
# shellcheck disable=SC2034  # globals used by the sourcing scripts
# lib/setup-common.sh: output, privilege and preflight helpers shared by
# scripts/setup-host.sh and scripts/install-waydroid.sh.
#
# The preflight structure (checkEnv: package manager, distro, escalation
# tool, super-user group, architecture) and command_exists are adapted from
# ChrisTitusTech/linutil (MIT), core/tabs/common-script.sh. See NOTICE.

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

DRY=${DRY:-0} YES=${YES:-0} PM_FORCE=${PM_FORCE:-}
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

# OS_RELEASE can be overridden (testing the per-distro paths with --dry-run)
OS_RELEASE=${ODL_OS_RELEASE:-/etc/os-release}
checkDistro() {
  DTYPE=unknown DVERSION="" DCODENAME="" DLIKE=""
  if [[ -r $OS_RELEASE ]]; then
    # shellcheck source=/dev/null
    IFS='|' read -r DTYPE DVERSION DCODENAME DLIKE < <(. "$OS_RELEASE" &&
      printf '%s|%s|%s|%s\n' "${ID:-unknown}" "${VERSION_ID:-}" "${VERSION_CODENAME:-}" "${ID_LIKE:-}")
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

checkEnv() {
  checkArch
  checkPackageManager
  checkDistro
  checkEscalationTool
  checkSuperUser
  printf 'Host: %s, package manager: %s, escalation: %s, user: %s\n' \
    "$DTYPE" "$PACKAGER" "${ESCALATION_TOOL:-none (root)}" "$ME"
}

