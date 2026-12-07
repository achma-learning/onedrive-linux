# onedrive-linux — AI Context File
_Last synced: 2026-12-07 @ da8ac85_

## 1. What This Is (Plain English)
- **In one sentence:** it keeps a full, always-available copy of a university OneDrive in `~/OneDrive` on a Linux PC, by running Microsoft's own OneDrive app inside a small Windows virtual machine and copying files between that VM and Linux with Syncthing.
- **Why it exists:** the university's Microsoft 365 tenant blocks every Linux OneDrive client ("Need admin approval"), but the official Windows client is allowed. So Windows gets a tiny box to live in.
- **Who uses it:** the repo owner first, public on GitHub (MIT). People will point it at their real university files, so be careful with anything that deletes, moves or mounts.
- **Vibe:** polished personal tool. Bash scripts with real `--help`, `--dry-run` and idempotent installers, plus CI. Never tested end to end on real hardware by the AI (see §7).

## 2. How To Run It
- **Setup once (Fedora or Debian, x86_64, VT-x/AMD-V on):**
  ```bash
  git clone https://github.com/achma-learning/onedrive-linux.git && cd onedrive-linux
  ./install.sh                      # host setup (asks), commands, launchers, config
  # log out and back in (libvirt group)
  onedrive-create-vm                # builds the Windows VM unattended (30-60 min)
  odvm                              # sign in to OneDrive in the VM window
  odpair                            # pairs Syncthing on both sides
  ```
- **Run it:** `onedrive` (VM in the background with live sync + opens the folder), or `ods` (one sync round, then the VM shuts down). Check with `odst`.
- **Try without changing anything:** `./install.sh --dry-run`, `onedrive-create-vm --edition win11-iot-ltsc --dry-run`, `scripts/setup-host.sh --dry-run --yes`.
- **Build / deploy:** none. Scripts are copied to `~/.local/share/onedrive-linux/` and symlinked into `~/.local/bin` (`install.sh`).
- **Required env vars:** none (there is no `.env`). Settings live in `~/.config/onedrive-linux.conf` (keys in `config/onedrive-linux.conf.example`; `VM_DEVICE_ID` and `FOLDER_ID` are written by `odpair`). Optional overrides: `ONEDRIVE_LINUX_CONF`, `ODL_ISO_DIR`, `NO_COLOR`; test-only: `ODL_OS_RELEASE`, `ODL_SYSFS_DRM`, `ODL_WD_HELPER`, `ODL_WD_CFG`. `ST_API_KEY` is read from Syncthing's own `config.xml` when empty.

## 3. Tech Stack
- **Language + runtime:** Bash (uses `mapfile`, `${x,,}`, `shopt -u patsub_replacement` for bash 5.2), GNU coreutils, `jq`, `curl`. Guest side: Windows PowerShell 5.1 (`templates/*.ps1`) and an `autounattend.xml` answer file. Small inline Python 3 for INI edits (`scripts/install-waydroid.sh` `cfg_set`).
- **Key tools:** libvirt + QEMU/KVM (`virsh`, `virt-install`, `virt-viewer`), OVMF + swtpm (Windows 11), `xorriso` + `wimlib` (`wiminfo`), `udisksctl`, Syncthing (host user service), QEMU guest agent. Optional: Flatpak/AppImage, Waydroid + `cage` + `bindfs`.
- **What kind of project:** a set of CLI commands plus installers; no build step, no package manifest.
- **External services:** Syncthing REST API on `127.0.0.1:8384`; Microsoft downloads (OneDrive, WebView2 via `go.microsoft.com/fwlink`); IoT LTSC ISOs from the third-party mirror `dl.bobpony.com` (`lib/editions.sh:48,61`); virtio-win from `fedorapeople.org` (`bin/onedrive-create-vm:15`); GitHub API (Syncthing Windows installer, ArtCraft releases); `apt.syncthing.net`; Flathub API; `repo.waydro.id` / `ota.waydro.id` (Waydroid).

## 4. Code Map (The Important Files Only)
- `install.sh` — **start here.** The install order: setup-host → commands → (print `onedrive-create-vm`) → `odpair` if the VM is ready → office apps → Waydroid (only `--with-waydroid` or an explicit yes; `--yes` alone never installs it).
- `lib/common.sh` — sourced by every `bin/*`: output, `load_config` (defaults + numeric validation), `virsh` wrappers, Syncthing API (`api`, `st_*`), guest agent (`ga_exec`, `ga_ps`), `conf_set`. `ODL_VERSION` lives here.
- `bin/onedrive-sync` — the "is the sync finished?" logic: a signature of Syncthing API values must stay unchanged for `QUIET_SECS` and VM traffic must stay under `NET_IDLE_KBPS` (the host can't see OneDrive's queue).
- `bin/onedrive` / `onedrive-open` / `onedrive-vm` / `onedrive-stop` / `onedrive-status` — the daily commands (aliases: none, `odo`, `odvm`, `odx`, `odst`).
- `bin/onedrive-create-vm` + `lib/editions.sh` — edition profiles, ISO download + SHA-256 gate, answer-file rendering, `virt-install` args (`edition_virt_install_args`), wait for `C:\onedrive-linux\READY`.
- `templates/postinstall.ps1` (+ `odl-common.ps1`) — runs inside Windows at first logon: guest tools, power, WebView2, OneDrive (signature-checked), Files On-Demand off, Syncthing, repair tasks. Step markers in `C:\onedrive-linux\state\`.
- `templates/fix-onedrive.ps1` / `bin/onedrive-fix` — the "OneDrive won't launch" repair. `templates/syncthing-helper.ps1` / `bin/onedrive-pair` — pairing.
- `scripts/setup-host.sh` + `lib/setup-common.sh` — linutil-style host preparation (shared preflight `checkEnv`).
- `scripts/install-waydroid.sh`, `scripts/waydroid-helper`, `lib/waydroid.sh`, `bin/onedrive-android(-stop)` — optional Android (`oda`/`odax`).
- `scripts/install-artcraft.sh` — optional office apps (AppImages checked against `SHA256SUMS.txt`).
- `.github/workflows/shellcheck.yml` — the only CI: `bash -n`, `shellcheck -x`, `--help` smoke tests, installer dry runs per distro, xmllint, PSScriptAnalyzer, legacy-`odv` grep.

## 5. Rules For Editing This Code
- Every script: `#!/usr/bin/env bash` + `set -euo pipefail`; must pass `shellcheck -x` (CI). `bin/*` find the lib with `SELF=$(readlink -f "${BASH_SOURCE[0]}")` because they run through symlinks.
- Every command has `-h/--help`; every installer has `--dry-run` and is idempotent (green ✔ = already done, yellow → = doing it).
- Command naming: long `onedrive-*` name + short `od*` alias. Add new ones to `LINKS` in `install.sh`, `NAMES` in `uninstall.sh` and the README table.
- Never include or download product keys or activation tools. The Windows password is read with `read -s` and never written to config; the generated unattend ISO/XML holding it is deleted after install.
- Downloads: HTTPS only (`--proto =https --proto-redir =https`) and checksum-verified, or refused unless the user passes an explicit flag (`--accept-unverified-iso`).
- Root actions from user commands go only through `scripts/waydroid-helper` (paths derived from `SUDO_USER`/`PKEXEC_UID`, never from arguments).
- Optional parts stay optional: Waydroid never installs implicitly; office apps are asked with default No.
- Guest scripts must run on Windows PowerShell 5.1 (no PS 7 syntax). Keep `autounattend.xml` well-formed (CI runs xmllint).
- User-facing text: plain English, short sentences. Update `CHANGELOG.md` for user-visible changes.

## 6. Fragile Bits & Landmines
- **Hard-won fixes (symptom → fix):**
  - VM powered off at Setup's first reboot → `virt-install --import` with per-disk `boot.order` instead of install mode (install mode + `--noautoconsole` sets `on_reboot=destroy`).
  - "Press any key to boot from CD" timed out → `virsh send-key` Enter loop for ~25 s after start (`bin/onedrive-create-vm`).
  - Passwords with `&` corrupted in the XML → bash 5.2 `patsub_replacement`; `shopt -u patsub_replacement` at the top of `onedrive-create-vm`.
  - Endless retry loop in `ga_exec` → `jq --args` treated `-NoProfile` as a jq option; the argv array is built NUL-separated via stdin (`lib/common.sh` `ga_exec`).
  - Printed commands broke on commas → `printf %q` escapes them; `print_cmd` quotes by hand.
  - Fedora reverted nsswitch edits → write `/etc/authselect/user-nsswitch.conf` + `authselect apply-changes`.
  - QEMU couldn't open ISOs under `$HOME` → `setfacl u:qemu|libvirt-qemu:x` on the parent dirs (`grant_qemu_access`).
  - OneDrive refuses to run elevated → two repair tasks: user logon (Limited, `-Launch`) and startup as SYSTEM.
  - VM couldn't reach host Syncthing on Fedora → firewalld zone `libvirt` needs service `syncthing` (`setupFirewall` in `scripts/setup-host.sh`; it was lost once in a rewrite).
  - Waydroid on X11: the session must start inside `cage` via `show-full-ui`; a session started first binds to a missing `wayland-0` (`bin/onedrive-android`).
  - bindfs on fuse3 rejects `-o nonempty`; don't add it back.
- **Skip on cleanup passes:**
  - `discard=unmap` in virt-install args is a legacy alias, kept for older virt-install.
  - File-level `# shellcheck disable=SC2034` in `lib/*.sh` (globals used by the sourcing scripts).
  - `@HOME@` placeholders in `desktop/*.desktop` (replaced by `install.sh`).
  - The `odv` mentions in `install.sh`/`uninstall.sh`/CHANGELOG (legacy-alias cleanup; CI greps everywhere else).
  - The `sha256` cache file next to ISOs is keyed by size + mtime on purpose.
  - Empty `ED_ISO_SHA256` values: Microsoft publishes no hash for these files (sources cited in `lib/editions.sh`). Don't invent one.
- **Dangerous:** never `rm -rf ~/.local/share/waydroid` while `~/OneDrive` is mounted inside it (it would delete OneDrive files); uninstall checks `findmnt` and uses `--one-file-system`. `ods` must only shut down a VM it started (`VM_STARTED_BY_US`).
- **Easy to forget:** `.stignore` is not synced between Syncthing devices, so `odpair` writes it on both sides.

## 7. Current State
- **Last shipped:** 2.0.0 (2026-12-07): unattended VM creation for 4 editions, `odfix`, `odpair`, `setup-host.sh`, optional office apps and optional Waydroid (`oda`/`odax`). See `CHANGELOG.md`.
- **Working on now:** merging PR #1 (`ccr-43889794-30gxxb` → `main`).
- **Next up:**
  1. A real end-to-end run on hardware: `onedrive-create-vm` (only dry runs, `virt-install --opt=?` checks and fake guest agents so far), and Waydroid (`oda`/`odax` tested against stubs only; the bindfs ownership mapping is untested).
  2. ISO hashes: fill `ED_ISO_SHA256` if a trustworthy published value appears.
  3. Repo description/topics on GitHub (the API refused from the AI session).

## 8. Update Protocol (Verbatim)
> **For the AI Assistant:** When asked to "Update CONTEXT.md":
> 1. Re-run Phase 0 — check for new or changed `CLAUDE.md` / `AGENTS.md` / `GEMINI.md` / `.github/` files, merge what's new, and re-run Phase 3 so each of them still points to `CONTEXT.md`.
> 2. Re-scan the tree, manifests, and `.github/workflows/` for drift.
> 3. Read our recent conversation for new decisions, fragile bits discovered, or shifted goals.
> 4. Refresh the `_Last synced_` line with today's date and current commit SHA.
> 5. Rewrite — do not append. One clean source of truth. Preserve still-true content, revise the rest.
> 6. Keep §1 and §2 in plain English. Keep the file under ~200 lines.
