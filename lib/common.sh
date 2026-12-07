# shellcheck shell=bash
# This library defines globals that the bin/ scripts consume.
# shellcheck disable=SC2034
# lib/common.sh: shared helpers for the onedrive-linux commands.
# This file is sourced, never executed. It provides:
#   - output helpers (info/ok/warn/die) + desktop notifications
#   - config loading with defaults
#   - libvirt helpers (virsh wrapper, VM start/stop, VM network counters)
#   - Syncthing REST API helpers

ODL_VERSION="1.0.0"
PROG=${PROG:-${0##*/}}
ODL_CONFIG=${ONEDRIVE_LINUX_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/onedrive-linux.conf}

# --------------------------------------------------------------------------
# Output
# --------------------------------------------------------------------------
if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
  C_RED=$'\e[31m' C_GREEN=$'\e[32m' C_YELLOW=$'\e[33m' C_BLUE=$'\e[34m'
  C_BOLD=$'\e[1m' C_DIM=$'\e[2m' C_RESET=$'\e[0m'
  IS_TTY=1
else
  C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_BOLD='' C_DIM='' C_RESET=''
  IS_TTY=0
fi

info() { printf '%s\n' "$*"; }
ok()   { printf '%s✔%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s%s: warning:%s %s\n' "$C_YELLOW" "$PROG" "$C_RESET" "$*" >&2; }

# notify [-u low|normal|critical] TITLE [BODY]
# Desktop notification (skipped silently if notify-send or a session bus is
# missing). Never fails.
notify() {
  local urgency=normal
  if [[ ${1:-} == -u ]]; then urgency=$2; shift 2; fi
  local title=$1 body=${2:-}
  if command -v notify-send >/dev/null 2>&1 &&
     [[ -n ${DBUS_SESSION_BUS_ADDRESS:-}${DISPLAY:-}${WAYLAND_DISPLAY:-} ]]; then
    notify-send -a "OneDrive" -u "$urgency" -i "${NOTIFY_ICON:-folder-remote}" \
      "$title" "$body" >/dev/null 2>&1 || true
  fi
}

# die MESSAGE: print to stderr, send a critical notification, exit 1
# (exit code overridable through DIE_CODE).
die() {
  printf '%s%s: error:%s %s\n' "$C_RED" "$PROG" "$C_RESET" "$*" >&2
  notify -u critical "OneDrive: ${PROG}" "$*"
  exit "${DIE_CODE:-1}"
}

# need_cmd CMD...: die listing every missing command.
need_cmd() {
  local c missing=()
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
  done
  if ((${#missing[@]})); then
    die "missing required command(s): ${missing[*]} (run install.sh or install them with your package manager)"
  fi
}

# human_bytes N: 1.5GiB style if numfmt is available.
human_bytes() {
  if command -v numfmt >/dev/null 2>&1; then
    numfmt --to=iec-i --suffix=B --format='%.1f' "${1:-0}" 2>/dev/null || printf '%s B' "$1"
  else
    printf '%s B' "$1"
  fi
}

# human_age EPOCH_SECONDS: "5 min ago" style.
human_age() {
  local d=$(( $(date +%s) - $1 ))
  if   ((d < 0));      then printf 'in the future'
  elif ((d < 90));     then printf '%d s ago' "$d"
  elif ((d < 5400));   then printf '%d min ago' $((d / 60))
  elif ((d < 172800)); then printf '%d h ago' $((d / 3600))
  else                      printf '%d days ago' $((d / 86400))
  fi
}

# --------------------------------------------------------------------------
# Config
# --------------------------------------------------------------------------
load_config() {
  # Defaults (see config/onedrive-linux.conf.example for documentation).
  VM="win-onedrive"
  ONEDRIVE_DIR="$HOME/OneDrive"
  FOLDER_ID="onedrive"
  VM_DEVICE_ID=""
  ST_URL="http://127.0.0.1:8384"
  ST_API_KEY=""
  ST_INSECURE=0
  QUIET_SECS=180
  MAX_WAIT=3600
  POLL_SECS=10
  NET_IDLE_KBPS=64
  SHUTDOWN_TIMEOUT=120
  LIBVIRT_URI="qemu:///system"
  NOTIFY_ICON="folder-remote"
  ANDROID_SHARE=1
  ANDROID_TIMEOUT=120

  if [[ -f $ODL_CONFIG ]]; then
    # shellcheck source=/dev/null
    source "$ODL_CONFIG" || die "failed to load config file $ODL_CONFIG"
  fi

  ONEDRIVE_DIR=${ONEDRIVE_DIR%/}
  ST_URL=${ST_URL%/}
  local v
  for v in QUIET_SECS MAX_WAIT POLL_SECS NET_IDLE_KBPS SHUTDOWN_TIMEOUT ST_INSECURE ANDROID_SHARE ANDROID_TIMEOUT; do
    [[ ${!v} =~ ^[0-9]+$ ]] || die "$v must be a non-negative integer (got '${!v}') in $ODL_CONFIG"
  done
  ((POLL_SECS > 0)) || POLL_SECS=10
}

# --------------------------------------------------------------------------
# libvirt
# --------------------------------------------------------------------------
vsh() { virsh --connect "$LIBVIRT_URI" "$@"; }

# vm_state: prints e.g. "running", "shut off", "paused"; empty if unknown.
vm_state() {
  vsh domstate --domain "$VM" 2>/dev/null | sed -n '1{s/[[:space:]]*$//;p}'
}

# vm_check: die with a helpful hint if libvirt or the domain is unreachable.
vm_check() {
  need_cmd virsh
  if ! vsh uri >/dev/null 2>&1; then
    die "cannot connect to libvirt at $LIBVIRT_URI. Is libvirtd/virtqemud running, and are you in the 'libvirt' group? (log out and back in after install.sh)"
  fi
  if ! vsh dominfo --domain "$VM" >/dev/null 2>&1; then
    die "VM '$VM' not found on $LIBVIRT_URI. Create it (docs/windows-vm-setup.md) or set VM= in $ODL_CONFIG"
  fi
}

# vm_ensure_running: start/resume/wake the VM as needed.
# Sets VM_STARTED_BY_US=1 only if the VM was powered off and we booted it.
VM_STARTED_BY_US=0
vm_ensure_running() {
  local state i
  state=$(vm_state)
  case $state in
    running)
      info "VM '$VM' is already running." ;;
    paused)
      info "VM '$VM' is paused: resuming…"
      vsh resume --domain "$VM" >/dev/null || die "could not resume VM '$VM'" ;;
    pmsuspended)
      info "VM '$VM' is suspended: waking up…"
      vsh dompmwakeup --domain "$VM" >/dev/null || die "could not wake VM '$VM'" ;;
    "in shutdown")
      info "VM '$VM' is shutting down: waiting for it to finish before starting…"
      for ((i = 0; i < 60; i++)); do
        [[ $(vm_state) == "shut off" ]] && break
        sleep 2
      done
      [[ $(vm_state) == "shut off" ]] || die "VM '$VM' is stuck shutting down"
      vm_ensure_running
      return ;;
    "shut off" | crashed)
      info "Starting VM '$VM'…"
      vsh start --domain "$VM" >/dev/null || die "could not start VM '$VM'"
      VM_STARTED_BY_US=1 ;;
    "")
      die "cannot read the state of VM '$VM'" ;;
    *)
      die "VM '$VM' is in an unexpected state: $state" ;;
  esac
}

# vm_shutdown TIMEOUT: graceful ACPI/agent shutdown; returns 1 on timeout.
vm_shutdown() {
  local timeout=${1:-120} start=$SECONDS state resent=0
  state=$(vm_state)
  [[ $state == "shut off" ]] && return 0
  if [[ $state == paused ]]; then
    vsh resume --domain "$VM" >/dev/null 2>&1 || true
  fi
  vsh shutdown --domain "$VM" >/dev/null || return 1
  while ((SECONDS - start < timeout)); do
    sleep 3
    [[ $(vm_state) == "shut off" ]] && return 0
    # Windows occasionally swallows the first ACPI event; ask once more.
    if ((!resent && SECONDS - start >= 30)); then
      vsh shutdown --domain "$VM" >/dev/null 2>&1 || true
      resent=1
    fi
  done
  return 1
}

# vm_net_bytes: total rx+tx bytes over all the VM's NICs (0 if unknown).
# Used as a proxy for "OneDrive is still transferring inside the VM".
vm_net_bytes() {
  vsh domstats --interface "$VM" 2>/dev/null |
    awk -F= '/net\.[0-9]+\.(rx|tx)\.bytes=/ { s += $2 } END { printf "%d\n", s }'
}

# --------------------------------------------------------------------------
# Syncthing REST API
# --------------------------------------------------------------------------
# uri_encode STRING
uri_encode() { jq -rn --arg v "$1" '$v|@uri'; }

# st_load_api_key: fill ST_API_KEY from Syncthing's config.xml when empty.
st_load_api_key() {
  [[ -n $ST_API_KEY ]] && return 0
  local f
  for f in "${XDG_STATE_HOME:-$HOME/.local/state}/syncthing/config.xml" \
           "${XDG_CONFIG_HOME:-$HOME/.config}/syncthing/config.xml"; do
    if [[ -r $f ]]; then
      ST_API_KEY=$(sed -n 's:.*<apikey>\([^<]*\)</apikey>.*:\1:p' "$f" | head -n1)
      [[ -n $ST_API_KEY ]] && return 0
    fi
  done
  die "no Syncthing API key: set ST_API_KEY in $ODL_CONFIG (Syncthing GUI → Actions → Settings → API Key)"
}

# api PATH [curl args...]: GET (or whatever the extra args say) on the host's
# Syncthing; prints the body, fails on HTTP errors.
api() {
  local path=$1; shift
  local opts=(-fsS --max-time 15 -H "X-API-Key: $ST_API_KEY")
  if ((ST_INSECURE)); then opts+=(-k); fi
  curl "${opts[@]}" "$@" "$ST_URL$path"
}
api_post() { api "$1" -X POST; }

st_ping() { api /rest/system/ping >/dev/null 2>&1; }

# st_ensure_up: make sure the host's Syncthing answers; try to start the
# systemd user service if it does not.
st_ensure_up() {
  st_ping && return 0
  if command -v systemctl >/dev/null 2>&1; then
    info "Host Syncthing is not answering: starting the user service…"
    systemctl --user start syncthing.service >/dev/null 2>&1 || true
    local i
    for ((i = 0; i < 15; i++)); do
      sleep 2
      st_ping && return 0
    done
  fi
  die "the host's Syncthing does not answer at $ST_URL (check 'systemctl --user status syncthing' and ST_URL/ST_API_KEY)"
}

# st_require_ids: VM_DEVICE_ID and FOLDER_ID must exist on the host.
# Sets FOLDER_Q / DEVICE_Q (URL-encoded).
st_require_ids() {
  [[ -n $VM_DEVICE_ID ]] || die "VM_DEVICE_ID is empty: put the VM's Syncthing device ID in $ODL_CONFIG"
  FOLDER_Q=$(uri_encode "$FOLDER_ID")
  DEVICE_Q=$(uri_encode "$VM_DEVICE_ID")
  api "/rest/config/devices/$DEVICE_Q" >/dev/null 2>&1 ||
    die "device $VM_DEVICE_ID is not configured in the host's Syncthing (add the VM as a remote device)"
  api "/rest/config/folders/$FOLDER_Q" >/dev/null 2>&1 ||
    die "folder ID '$FOLDER_ID' does not exist in the host's Syncthing (share ~/OneDrive with this folder ID)"
}

# st_vm_connected: true if the VM's Syncthing is connected to the host.
st_vm_connected() {
  api /rest/system/connections 2>/dev/null |
    jq -e --arg d "$VM_DEVICE_ID" '.connections[$d].connected == true' >/dev/null 2>&1
}

# st_wait_connected TIMEOUT_SECS [PROGRESS_FN]: poll every POLL_SECS until the
# VM's Syncthing is connected. Calls PROGRESS_FN ELAPSED between polls if
# given. Returns 1 on timeout. Fails early if the VM stops running.
st_wait_connected() {
  local timeout=$1 progress=${2:-} start=$SECONDS
  while ! st_vm_connected; do
    if ((SECONDS - start >= timeout)); then return 1; fi
    if [[ $(vm_state) != running ]]; then return 1; fi
    if [[ -n $progress ]]; then "$progress" $((SECONDS - start)); fi
    sleep "$POLL_SECS"
  done
}

# st_rescan: ask the host's Syncthing to rescan the shared folder now.
st_rescan() {
  api_post "/rest/db/scan?folder=$FOLDER_Q" >/dev/null 2>&1
}

# open_detached PATH: xdg-open in its own session so closing the terminal
# (or the launcher) does not kill the file manager.
open_detached() {
  need_cmd xdg-open setsid
  setsid -f xdg-open "$1" >/dev/null 2>&1 </dev/null
}

# onedrive_path [SUBPATH]: absolute path inside ONEDRIVE_DIR; dies if missing.
onedrive_path() {
  [[ -d $ONEDRIVE_DIR ]] ||
    die "$ONEDRIVE_DIR does not exist (run install.sh or set ONEDRIVE_DIR in $ODL_CONFIG)"
  local sub=${1:-}
  sub=${sub#/}
  local target="$ONEDRIVE_DIR${sub:+/$sub}"
  [[ -e $target ]] || die "not found: $target"
  printf '%s\n' "$target"
}

# --------------------------------------------------------------------------
# QEMU guest agent (inside the Windows VM)
# --------------------------------------------------------------------------
ga_cmd() { vsh qemu-agent-command --domain "$VM" --timeout "${2:-15}" "$1" 2>/dev/null; }

# ga_ping: true if the guest agent answers.
ga_ping() { ga_cmd '{"execute":"guest-ping"}' 5 >/dev/null; }

# ga_exec TIMEOUT PROGRAM [ARGS...]: run PROGRAM in the guest (as SYSTEM, the
# agent's account) and wait for it. Sets GA_OUT / GA_ERR (decoded, CR stripped)
# and returns the program's exit code, 124 on timeout, 125 if the agent failed.
ga_exec() {
  local timeout=$1 prog=$2 req st pid start=$SECONDS
  shift 2
  GA_OUT="" GA_ERR=""
  # Arguments go through stdin, NUL-separated: jq would otherwise parse guest
  # arguments such as "-NoProfile" as its own options.
  local argv='[]'
  if (($#)); then argv=$(printf '%s\0' "$@" | jq -Rsc 'split("\u0000") | .[:-1]'); fi
  req=$(jq -cn --arg p "$prog" --argjson a "$argv" \
        '{execute: "guest-exec", arguments: {path: $p, arg: $a, "capture-output": true}}')
  pid=$(ga_cmd "$req" 30 | jq -r '.return.pid // empty') || return 125
  [[ $pid =~ ^[0-9]+$ ]] || return 125
  while :; do
    st=$(ga_cmd "{\"execute\":\"guest-exec-status\",\"arguments\":{\"pid\":$pid}}") || return 125
    [[ $(jq -r '.return.exited' <<<"$st") == true ]] && break
    ((SECONDS - start < timeout)) || return 124
    sleep 1
  done
  GA_OUT=$(jq -r '.return["out-data"] // ""' <<<"$st" | base64 -d 2>/dev/null | tr -d '\r' || true)
  GA_ERR=$(jq -r '.return["err-data"] // ""' <<<"$st" | base64 -d 2>/dev/null | tr -d '\r' || true)
  return "$(jq -r '.return.exitcode // 1' <<<"$st")"
}

GUEST_DIR='C:\onedrive-linux'

# ga_ps TIMEOUT SCRIPT.ps1 [ARGS...]: run one of our guest scripts.
ga_ps() {
  local timeout=$1 script=$2
  shift 2
  ga_exec "$timeout" powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
    -File "$GUEST_DIR\\$script" "$@"
}

# ga_file_exists 'C:\path': true if the file exists in the guest. The path must
# not contain spaces (ours never do): cmd.exe /c quoting rules are fragile.
ga_file_exists() { ga_exec 30 cmd.exe /c "if exist $1 (exit 0) else (exit 1)"; }

# vm_edition: the edition recorded by onedrive-create-vm in the domain
# description ("onedrive-linux edition=<id>"), empty if unknown.
vm_edition() {
  vsh desc --domain "$VM" 2>/dev/null | sed -n 's/.*onedrive-linux edition=\([a-z0-9-]*\).*/\1/p' | head -n1
}

# conf_set KEY VALUE: set KEY="VALUE" in the user config (create if needed).
conf_set() {
  local key=$1 val=$2 tmp
  mkdir -p "$(dirname "$ODL_CONFIG")"
  [[ -e $ODL_CONFIG ]] || install -m 0600 /dev/null "$ODL_CONFIG"
  tmp=$(mktemp "$ODL_CONFIG.XXXXXX")
  if grep -qE "^[[:space:]]*$key=" "$ODL_CONFIG"; then
    awk -v k="$key" -v v="$val" 'BEGIN { re = "^[[:space:]]*" k "=" }
      $0 ~ re { print k "=\"" v "\""; next } { print }' "$ODL_CONFIG" >"$tmp"
  else
    cat "$ODL_CONFIG" >"$tmp"
    printf '%s="%s"\n' "$key" "$val" >>"$tmp"
  fi
  chmod 0600 "$tmp"
  mv "$tmp" "$ODL_CONFIG"
}
