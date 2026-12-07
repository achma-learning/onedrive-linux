#!/usr/bin/env bash
# scripts/install-artcraft.sh: install ArtCraft's "Crafting Apps" on the host so
# files in ~/OneDrive open in native, open-source apps:
#   WordCraft (.docx)  DeckCraft (.pptx)  GridCraft (.xlsx)  PdfCraft (.pdf)
# Upstream: https://getartcraft.com/apps (GitHub org "storytold", MIT/Apache-2.0).
# The apps are early/alpha software: keep a backup before saving important files.
#
# Order of preference:
#   1. Flathub      if the app has a Flathub ID below (flathub remote added if needed,
#                   as in linutil's checkFlatpak)
#   2. AppImage     from the app's GitHub release, verified against the release's
#                   SHA256SUMS.txt, extracted to ~/.local/share/onedrive-linux/apps/
#                   (no FUSE needed) + a .desktop launcher
#   3. Snap         only with --snap
set -euo pipefail

# --------------------------------------------------------------------------
# App table: key | name | GitHub repo | pinned fallback version | MIME type | Flathub ID
# Flathub IDs: checked 2026-12-07 with https://flathub.org/api/v2/search for
# wordcraft/deckcraft/gridcraft/pdfcraft/artcraft/storytold: NONE of the apps is
# on Flathub (upstream ships .flatpak bundles/AppImages on GitHub instead).
# Fill an ID in only after verifying it on flathub.org; a name search is not
# trusted (anyone can publish a look-alike).
# Pinned versions = latest on getartcraft.com on 2026-12-07; used only when the
# GitHub API is unreachable.
# --------------------------------------------------------------------------
APPS=(
  "word|WordCraft|storytold/wordcraft|0.20.2|application/vnd.openxmlformats-officedocument.wordprocessingml.document|"
  "deck|DeckCraft|storytold/deckcraft|0.20.0|application/vnd.openxmlformats-officedocument.presentationml.presentation|"
  "grid|GridCraft|storytold/gridcraft|0.20.0|application/vnd.openxmlformats-officedocument.spreadsheetml.sheet|"
  "pdf|PdfCraft|storytold/pdfcraft|0.23.2|application/pdf|"
)

APPS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/onedrive-linux/apps"
DESK_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"

if [[ -t 1 && -z ${NO_COLOR:-} ]]; then RC=$'\e[0m' RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' CYAN=$'\e[36m' BOLD=$'\e[1m'
else RC='' RED='' GREEN='' YELLOW='' CYAN='' BOLD=''; fi
already() { printf '%s✔ %s%s\n' "$GREEN" "$*" "$RC"; }
doing()   { printf '%s→ %s%s\n' "$YELLOW" "$*" "$RC"; }
warn()    { printf '%s! %s%s\n' "$YELLOW" "$*" "$RC" >&2; }
die()     { printf '%s✘ %s%s\n' "$RED" "$*" "$RC" >&2; exit 1; }
run()     { printf '  %s$ %s%s\n' "$CYAN" "$*" "$RC"; if ((!DRY)); then "$@"; fi; }
command_exists() { local c; for c in "$@"; do command -v "$c" >/dev/null 2>&1 || return 1; done; }

DRY=0 YES=0 UNINSTALL=0 SNAP=0 DEFAULTS=ask ONLY=""

usage() {
  cat <<EOF
Usage: install-artcraft.sh [--only word,deck,grid,pdf] [--uninstall] [--dry-run]
                           [--snap] [--set-defaults | --no-defaults] [--yes]

Installs WordCraft (.docx), DeckCraft (.pptx), GridCraft (.xlsx) and PdfCraft
(.pdf): Flathub if listed, else the official AppImage (SHA-256 verified),
Snap only with --snap. Idempotent.

  --only LIST      comma-separated subset: word, deck, grid, pdf
  --uninstall      remove the selected apps
  --snap           use the Snap Store instead (if the app is published there)
  --set-defaults   make them the default apps for .docx/.pptx/.xlsx/.pdf
  --no-defaults    don't ask about default apps
  -y, --yes        don't ask before installing (default apps still need
                   --set-defaults or an interactive yes)
  -n, --dry-run    print what would be done
  -h, --help       show this help
EOF
}

while (($#)); do
  case $1 in
    --only) ONLY=${2:-}; [[ -n $ONLY ]] || die "--only needs a list"; shift ;;
    --uninstall) UNINSTALL=1 ;;
    --snap) SNAP=1 ;;
    --set-defaults) DEFAULTS=yes ;;
    --no-defaults) DEFAULTS=no ;;
    -y | --yes) YES=1 ;;
    -n | --dry-run) DRY=1 ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done
((DRY)) && printf '%s(dry run: nothing will be changed)%s\n' "$YELLOW" "$RC"

case $(uname -m) in
  x86_64) ARCH=x86_64 ;;
  aarch64 | arm64) ARCH=aarch64 ;;
  *) die "unsupported architecture $(uname -m) (upstream builds: x86_64, aarch64)" ;;
esac

# selected apps
SELECTED=()
for row in "${APPS[@]}"; do
  key=${row%%|*}
  if [[ -z $ONLY || ",$ONLY," == *",$key,"* ]]; then SELECTED+=("$row"); fi
done
if [[ -n $ONLY ]]; then
  IFS=, read -ra wanted <<<"$ONLY"
  for w in "${wanted[@]}"; do
    [[ $w =~ ^(word|deck|grid|pdf)$ ]] || die "unknown app '$w' in --only (use word, deck, grid, pdf)"
  done
fi
((${#SELECTED[@]})) || die "nothing selected"

# --------------------------------------------------------------------------
# Flatpak / Flathub (linutil checkFlatpak style)
# --------------------------------------------------------------------------
checkFlatpak() {
  command_exists flatpak || die "flatpak is not installed (run scripts/setup-host.sh)"
  if flatpak remotes --user --columns=name 2>/dev/null | grep -qx flathub ||
     flatpak remotes --system --columns=name 2>/dev/null | grep -qx flathub; then
    already "flathub remote configured"
  else
    doing "adding the flathub remote (user)"
    run flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
  fi
}

# --------------------------------------------------------------------------
# GitHub release helpers
# --------------------------------------------------------------------------
latest_version() { # REPO PINNED
  local repo=$1 pinned=$2 tag=""
  if command_exists jq; then
    tag=$(curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null | jq -r '.tag_name // empty' 2>/dev/null || true)
  fi
  if [[ -z $tag ]]; then   # no API: the /releases/latest redirect names the tag
    tag=$(curl -fsSI --max-time 20 "https://github.com/$repo/releases/latest" 2>/dev/null |
            tr -d '\r' | sed -n 's|^[Ll]ocation: .*/releases/tag/\(.*\)$|\1|p' | head -n1 || true)
  fi
  tag=${tag#v}
  if [[ $tag =~ ^[0-9]+(\.[0-9]+)*$ ]]; then printf '%s\n' "$tag"
  else warn "could not query the latest $repo release: using pinned $pinned" ; printf '%s\n' "$pinned"; fi
}

desktop_id() { printf 'onedrive-linux-%s.desktop' "$1"; }

install_appimage() { # key name repo pinned mime
  local key=$1 name=$2 repo=$3 pinned=$4 mime=$5 lname ver asset base dir expected actual desk src icon iconpath
  lname=${name,,}
  ver=$(latest_version "$repo" "$pinned")
  asset="$lname-$ver-linux-$ARCH.AppImage"
  base="https://github.com/$repo/releases/download/v$ver"
  dir="$APPS_DIR/$lname-$ver"
  desk="$DESK_DIR/$(desktop_id "$key")"
  if [[ -x $dir/AppRun && -e $desk ]]; then
    already "$name $ver already installed ($dir)"
    return 0
  fi
  doing "$name $ver: AppImage from $base/$asset"
  if ((DRY)); then
    run curl -fL --proto =https -o "$APPS_DIR/$asset" "$base/$asset"
    printf '  (verify against %s/SHA256SUMS.txt, extract with --appimage-extract to %s, launcher %s)\n' "$base" "$dir" "$desk"
    return 0
  fi
  mkdir -p "$APPS_DIR" "$DESK_DIR"
  local tmp
  tmp=$(mktemp -d "$APPS_DIR/.dl.XXXXXX")
  # shellcheck disable=SC2064  # expand $tmp now
  trap "rm -rf '$tmp'; trap - RETURN" RETURN
  curl -fL --proto =https --retry 3 -# -o "$tmp/$asset" "$base/$asset" || { warn "$name: download failed"; return 1; }
  curl -fsSL --proto =https --retry 3 -o "$tmp/SHA256SUMS.txt" "$base/SHA256SUMS.txt" ||
    { warn "$name: no SHA256SUMS.txt in the release: refusing to install an unverified file"; return 1; }
  expected=$(awk -v f="$asset" '$2 == f || $2 == "*" f { print $1; exit }' "$tmp/SHA256SUMS.txt")
  actual=$(sha256sum "$tmp/$asset" | awk '{print $1}')
  if [[ -z $expected ]]; then warn "$name: $asset not listed in SHA256SUMS.txt: refusing"; return 1; fi
  if [[ $expected != "$actual" ]]; then warn "$name: SHA-256 MISMATCH (expected $expected, got $actual): deleted"; return 1; fi
  already "$name: SHA-256 verified ($actual)"
  chmod +x "$tmp/$asset"
  (cd "$tmp" && "./$asset" --appimage-extract >/dev/null) || { warn "$name: extraction failed"; return 1; }
  rm -rf "$dir"
  mv "$tmp/squashfs-root" "$dir"
  ln -sfn "$lname-$ver" "$APPS_DIR/$lname"
  # drop older versions of this app
  find "$APPS_DIR" -maxdepth 1 -type d -name "$lname-*" ! -name "$lname-$ver" -exec rm -rf {} + 2>/dev/null || true

  # launcher: upstream .desktop if present, with Exec/Icon pointing into our copy
  src=$(find "$dir" -maxdepth 1 -name '*.desktop' | head -n1)
  icon=""
  [[ -n $src ]] && icon=$(sed -n 's/^Icon=//p' "$src" | head -n1)
  iconpath=$(find "$dir" -maxdepth 1 \( -name "$icon.png" -o -name "$icon.svg" \) 2>/dev/null | head -n1)
  [[ -z $iconpath && -e $dir/.DirIcon ]] && iconpath=$dir/.DirIcon
  {
    if [[ -n $src ]]; then
      grep -vE '^(Exec|TryExec|Icon|X-AppImage-[A-Za-z]*)=' "$src"
    else
      printf '[Desktop Entry]\nType=Application\nName=%s\nCategories=Office;\n' "$name"
    fi
    printf 'Exec=%s/%s/AppRun %%F\n' "$APPS_DIR" "$lname"
    [[ -n $iconpath ]] && printf 'Icon=%s\n' "$iconpath"
  } >"$desk.tmp"
  if ! grep -q "^MimeType=.*$mime" "$desk.tmp"; then
    if grep -q '^MimeType=' "$desk.tmp"; then
      sed -i "s|^MimeType=\(.*\)$|MimeType=\1;$mime;|; s|;;|;|g" "$desk.tmp"
    else
      printf 'MimeType=%s;\n' "$mime" >>"$desk.tmp"
    fi
  fi
  mv "$desk.tmp" "$desk"
  command_exists update-desktop-database && update-desktop-database "$DESK_DIR" >/dev/null 2>&1 || true
  already "$name $ver installed: launcher $desk"
}

install_one() { # row
  local key name repo pinned mime fid
  IFS='|' read -r key name repo pinned mime fid <<<"$1"
  if ((SNAP)); then
    command_exists snap || die "snap is not installed"
    if snap info "${name,,}" >/dev/null 2>&1; then
      if snap list "${name,,}" >/dev/null 2>&1; then already "$name (snap) already installed"
      else doing "$name from the Snap Store"; run sudo snap install "${name,,}"; fi
      DESKTOP_IDS[$key]="${name,,}_${name,,}.desktop"
    else
      warn "$name is not in the Snap Store"
    fi
    return 0
  fi
  if [[ -n $fid ]]; then
    checkFlatpak
    if flatpak info --user "$fid" >/dev/null 2>&1 || flatpak info --system "$fid" >/dev/null 2>&1; then
      already "$name ($fid) already installed from Flathub"
    else
      doing "$name from Flathub ($fid)"
      run flatpak install --user -y --noninteractive flathub "$fid"
    fi
    DESKTOP_IDS[$key]="$fid.desktop"
    return 0
  fi
  install_appimage "$key" "$name" "$repo" "$pinned" "$mime" && DESKTOP_IDS[$key]=$(desktop_id "$key")
}

uninstall_one() { # row
  local key name repo pinned mime fid lname
  IFS='|' read -r key name repo pinned mime fid <<<"$1"
  lname=${name,,}
  if [[ -n $fid ]] && command_exists flatpak && flatpak info --user "$fid" >/dev/null 2>&1; then
    run flatpak uninstall --user -y "$fid"
  fi
  if ((SNAP)) && command_exists snap && snap list "$lname" >/dev/null 2>&1; then run sudo snap remove "$lname"; fi
  if [[ -e $DESK_DIR/$(desktop_id "$key") ]]; then run rm -f "$DESK_DIR/$(desktop_id "$key")"; fi
  if compgen -G "$APPS_DIR/$lname*" >/dev/null; then run rm -rf "$APPS_DIR/$lname" "$APPS_DIR/$lname"-*; fi
  already "$name removed"
}

declare -A DESKTOP_IDS=()
if ((UNINSTALL)); then
  for row in "${SELECTED[@]}"; do uninstall_one "$row"; done
  command_exists update-desktop-database && ((!DRY)) && update-desktop-database "$DESK_DIR" >/dev/null 2>&1 || true
  echo "Note: default-app associations pointing to removed apps are simply ignored by your desktop."
  exit 0
fi

printf '%sArtCraft Crafting Apps%s: open-source (MIT/Apache-2.0), early/alpha quality.\n' "$BOLD" "$RC"
if ((!YES)) && [[ -t 0 ]]; then
  read -rp "Install ${#SELECTED[@]} app(s)? [Y/n] " a
  [[ ${a:-y} == [Yy]* ]] || exit 0
fi
command_exists curl sha256sum || die "curl and sha256sum are required"
failed=0
for row in "${SELECTED[@]}"; do install_one "$row" || failed=$((failed + 1)); done

# --------------------------------------------------------------------------
# Default applications for OneDrive files
# --------------------------------------------------------------------------
if [[ $DEFAULTS == ask ]]; then
  DEFAULTS=no
  if [[ -t 0 ]]; then
    read -rp "Make them the default apps for .docx/.pptx/.xlsx/.pdf (xdg-mime)? [y/N] " a
    [[ ${a:-n} == [Yy]* ]] && DEFAULTS=yes
  fi
fi
if [[ $DEFAULTS == yes ]]; then
  command_exists xdg-mime || die "xdg-mime not found (package xdg-utils)"
  for row in "${SELECTED[@]}"; do
    IFS='|' read -r key name _ _ mime _ <<<"$row"
    if [[ -n ${DESKTOP_IDS[$key]:-} ]]; then
      run xdg-mime default "${DESKTOP_IDS[$key]}" "$mime"
    elif ((DRY)); then
      run xdg-mime default "$(desktop_id "$key")" "$mime"
    fi
  done
fi
((failed == 0)) || die "$failed app(s) could not be installed (see above)"
