#!/usr/bin/env bash
# uninstall.sh: remove onedrive-linux from ~/.local.
# Never touches ~/OneDrive, system packages, the VM or Syncthing.
set -euo pipefail

SHARE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/onedrive-linux"
APP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
BIN_DIR="$HOME/.local/bin"
CONF_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/onedrive-linux.conf"
# current names + legacy ones (odv = old alias of onedrive-vm, now odvm)
NAMES=(onedrive onedrive-open odo onedrive-vm odvm onedrive-sync ods
       onedrive-status odst onedrive-stop odx onedrive-create-vm
       onedrive-fix odfix onedrive-pair odpair onedrive-android oda
       onedrive-android-stop odax odv)
DESKTOP_FILES=(onedrive.desktop onedrive-open.desktop onedrive-vm.desktop onedrive-sync.desktop
               onedrive-android.desktop onedrive-android-stop.desktop)

DRY=0 PURGE=0
usage() {
  cat <<USAGE
Usage: uninstall.sh [--purge] [--dry-run]

Removes the command links (only those pointing into $SHARE_DIR), the
desktop launchers and $SHARE_DIR (scripts, cached ISOs in iso/, office
apps installed as AppImages in apps/). Keeps ~/OneDrive, the VM, Syncthing
and all packages. Office apps: run scripts/install-artcraft.sh --uninstall
first if you installed them.

  --purge     also delete $CONF_FILE
  --dry-run   print what would be removed
  -h, --help  show this help
USAGE
}
while (($#)); do
  case $1 in
    --purge) PURGE=1 ;;
    --dry-run) DRY=1 ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; echo "error: unknown option: $1" >&2; exit 1 ;;
  esac
  shift
done

run() { printf '+ %s\n' "$*"; if ((!DRY)); then "$@"; fi; }

for name in "${NAMES[@]}"; do
  dest="$BIN_DIR/$name"
  [[ -e $dest || -L $dest ]] || continue
  if [[ -L $dest && $(readlink "$dest") == "$SHARE_DIR"/* ]]; then
    run rm -f "$dest"
  else
    echo "skipping $dest (not installed by onedrive-linux)"
  fi
done
for f in "${DESKTOP_FILES[@]}"; do
  if [[ -e $APP_DIR/$f ]]; then run rm -f "$APP_DIR/$f"; fi
done
if [[ -d $APP_DIR ]]; then
  # office-app launchers written by scripts/install-artcraft.sh
  while IFS= read -r -d '' f; do run rm -f "$f"; done \
    < <(find "$APP_DIR" -maxdepth 1 -name 'onedrive-linux-*.desktop' -print0)
fi
if [[ -x /usr/local/libexec/onedrive-linux/waydroid-helper ]]; then
  echo "note: Waydroid's root helper is still installed: run scripts/install-waydroid.sh --uninstall"
fi
if [[ -d $SHARE_DIR ]]; then run rm -rf "$SHARE_DIR"; fi
if ((PURGE)) && [[ -e $CONF_FILE ]]; then run rm -f "$CONF_FILE"; fi

echo "onedrive-linux removed. Your files in ~/OneDrive were not touched."
((PURGE)) || echo "Config kept: $CONF_FILE (use --purge to delete it)."
