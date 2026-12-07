# Troubleshooting & FAQ

Start with **`odst`**. It shows each link of the chain
(VM → Syncthing → folder → completion) and usually points at the broken one.

## Install / libvirt

**`cannot connect to libvirt at qemu:///system`**
You are not in the `libvirt` group yet, or the daemon is not running.
- `id -nG | grep libvirt`. If missing, log out and back in after `install.sh`.
- Fedora: `systemctl status virtqemud.socket`. Debian: `systemctl status libvirtd`.

**`VM 'win-onedrive' not found`**
`virsh -c qemu:///system list --all` shows the real name; set `VM=` in
`~/.config/onedrive-linux.conf`. A VM created with *virt-manager* in "QEMU/KVM
User session" lives under `qemu:///session`; set `LIBVIRT_URI` accordingly.

**`command not found: odo`** (etc.)
`~/.local/bin` is not in your `PATH`. Add `export PATH="$HOME/.local/bin:$PATH"`
to `~/.bashrc` (or `~/.zshrc`) and open a new terminal.

**`onedrive` runs a different program**
You have another OneDrive client installed (e.g. `/usr/bin/onedrive` from
abraunegg). `install.sh` warns about it. Put `~/.local/bin` first in `PATH`,
or remove the other client (it can't work with your tenant anyway).

## Syncthing

**VM never connects (`ods` times out at "waiting for the VM's Syncthing")**
1. VM console (`odvm`): is Syncthing/SyncTrayzor running after auto-login?
2. In the VM's Syncthing, the host device's address should be
   `tcp://192.168.122.1:22000, dynamic`.
3. Host firewall: Fedora `sudo firewall-cmd --zone=libvirt --list-services`
   must include `syncthing` (re-run `install.sh` or add it). With `ufw`:
   `sudo ufw allow from 192.168.122.0/24 to any port 22000 proto tcp`.
4. Windows firewall: network profile **Private**, Syncthing allowed.
5. `VM_DEVICE_ID` in the config must match the VM's ID exactly.

**`no Syncthing API key`**
The key is read from `~/.local/state/syncthing/config.xml` (Syncthing ≥ 1.27)
or `~/.config/syncthing/config.xml`. If yours lives elsewhere, copy it from
GUI → Actions → Settings → *API Key* into `ST_API_KEY=`.

**`folder ID 'onedrive' does not exist`**
The Syncthing folder ID (not the label) must be identical on host, VM and in
`FOLDER_ID=`. It is shown in the folder's *Edit* dialog.

**Files fail with "invalid filename" / never reach the VM**
Windows (NTFS) and OneDrive refuse some names that Linux allows:
- characters `\ : * ? " < > |`
- names ending in a space or a dot
- reserved names: `CON`, `PRN`, `AUX`, `NUL`, `COM1…9`, `LPT1…9`
- two names differing only by case (`Notes.txt` vs `notes.txt`)
- paths longer than 400 characters (OneDrive limit)

Rename them on the host. Syncthing's GUI on the host lists them under
*Failed Items*.

**Lots of `*.sync-conflict-*` files**
Something edited the same file on both sides between two syncs. Compare, keep
one, delete the other. See the conflict note in
[windows-vm-setup.md](windows-vm-setup.md#conflicts-know-the-two-flavours).

## `onedrive-sync` (`ods`)

**It takes ~3 minutes even when nothing changed.**
By design: a round only ends after `QUIET_SECS` (default 180 s) without any
change. OneDrive needs time after boot to ask the cloud for changes and
download them. Lower it with `ods --quiet-secs 90` if your OneDrive is small
and you accept the risk of stopping too early.

**It never finishes / times out, VM left running.**
- Something keeps changing (an app writing into `~/OneDrive` continuously?).
- The VM's network stays busy (> `NET_IDLE_KBPS`, default 64 KiB/s): a big
  OneDrive transfer (good, let it finish) or **Windows Update** downloading.
  Let it run, or raise `NET_IDLE_KBPS`, or set it to `0` to ignore traffic.
- Run `odst` in another terminal to see what is not settled.

**Can it lose data when the VM is shut down too early?**
No. The host can't see OneDrive's own upload queue inside the VM. If an upload
is interrupted by the shutdown, the file is already on the VM's disk and
OneDrive resumes the upload at the next boot (`onedrive` or `ods`). Only the
*timing* is affected: the cloud gets the file later.

**`another onedrive-sync is already running`**
A previous `ods` is still active (maybe started from a launcher or i3). The
lock is `$XDG_RUNTIME_DIR/onedrive-sync.lock` and is released automatically
when that process exits.

## VM

**`odx` times out ("still running after 120s")**
Windows ignored the ACPI request. Usual causes: power button not set to *Shut
down*, a pending update installing, or no guest agent. Look with `odvm`. As
last resort `odx --force` (hard power-off; OneDrive resumes on next boot).

**OneDrive keeps asking to sign in**
WebView2 / Credential Manager / AAD Broker were removed by a debloat script.
Reinstall *Microsoft Edge WebView2 Runtime* and repair Windows, or reinstall the
VM without debloat. Also check that the university didn't require MFA
re-registration: sign in once interactively via `odvm`.

**Do I need to keep the VM running?**
No. `~/OneDrive` is a normal folder on the host: open, edit, save offline.
Changes go up to the cloud the next time you run `onedrive` (live mode) or
`ods` (one round).

## Logs

- Host Syncthing: `journalctl --user -u syncthing -e`
- libvirt: `journalctl -u virtqemud -e` (Fedora) / `-u libvirtd` (Debian)
- VM console: `odvm`
