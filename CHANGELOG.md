# Changelog

All notable changes to this project are documented here.

## [Unreleased]

### Changed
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
