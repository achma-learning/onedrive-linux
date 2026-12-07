# Changelog

All notable changes to this project are documented here.

## [Unreleased]

## [2.0.0] - 2026-12-07

VM-first setup: the Windows VM is now created and configured automatically.

### Added
- `scripts/setup-host.sh`: idempotent host preparation in linutil's style
  (preflight, KVM check, packages per distro, `libvirt`/`kvm` groups, libvirt
  daemons, default network, firewall port for Syncthing, nsswitch, Syncthing
  user service, self-test; `--dry-run`, `--yes`, menu).
- `onedrive-create-vm`: unattended Windows VM for 4 editions (Windows 10/11
  IoT Enterprise LTSC, 11 Enterprise, 11 Pro). IoT ISOs are downloaded over
  HTTPS and must match a SHA-256 or be accepted explicitly
  (`--accept-unverified-iso`; Microsoft publishes no hash for them).
  `templates/autounattend.xml` + `postinstall.ps1` install the virtio guest
  tools, WebView2, OneDrive (Authenticode-checked, Files On-Demand off) and
  Syncthing; the media containing the password are deleted afterwards.
- `onedrive-fix` / `odfix`: repairs "OneDrive installed but won't launch"
  (DisableFileSync policies) through the guest agent.
- `onedrive-pair` / `odpair`: pairs Syncthing on host and VM via their REST
  APIs and writes `VM_DEVICE_ID` / `FOLDER_ID` to the config.
- `scripts/install-artcraft.sh` (optional): WordCraft, DeckCraft, GridCraft,
  PdfCraft as checksum-verified AppImages (not on Flathub).
- `scripts/install-waydroid.sh` (optional, off by default): Android apps with
  Waydroid; `onedrive-android` / `oda` (starts it on demand, `cage` on X11,
  mounts `~/OneDrive` into Android) and `onedrive-android-stop` / `odax`.
- `odst` shows the edition, KVM, default network, guest agent, the OneDrive
  process in the VM and a Waydroid section.
- `NOTICE` crediting ChrisTitusTech/linutil (MIT); `docs/optional-apps.md`.
- CI: dry runs of the installers per distro, xmllint, PSScriptAnalyzer.

### Changed
- `install.sh` follows the install order: host setup → commands → (create the
  VM) → pairing → optional apps; Waydroid only with `--with-waydroid` or an
  explicit yes. `uninstall.sh` knows the new commands and launchers.
- `odv` renamed to `odvm` (short alias of `onedrive-vm`). `install.sh` removes a
  leftover `~/.local/bin/odv` link if it points into the install directory;
  `uninstall.sh` removes both `odvm` and the legacy `odv` (same ownership check).
- `onedrive` is now its own command: it starts the VM headless (OneDrive + live
  Syncthing sync), opens the local folder immediately, and notifies when live
  sync is connected. The VM is left running.
- `onedrive-open` / `odo` = local folder only (never starts the VM).

## [1.0.0] - 2026-12-07

### Added
- Initial release: `onedrive-open`, `onedrive-vm`, `onedrive-sync`,
  `onedrive-status`, `onedrive-stop` with short aliases; `install.sh` /
  `uninstall.sh` for Fedora (dnf) and Debian (apt); desktop launchers; i3
  snippet; Syncthing ignore file; Windows VM setup guide; shellcheck CI.
