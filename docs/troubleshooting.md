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
   must include `syncthing` (re-run `scripts/setup-host.sh` or add it). With `ufw`:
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


## Host setup & VM creation

**`/dev/kvm is missing`**
Hardware virtualisation is off. Enable **VT-x** (Intel) / **AMD-V / SVM** (AMD)
in the BIOS/UEFI setup and reboot. `setup-host.sh` prints how many CPU threads
advertise `vmx`/`svm`; 0 means the BIOS hides it.

**`network 'default' is not active`**
`sudo virsh -c qemu:///system net-start default` and
`sudo virsh -c qemu:///system net-autostart default` (or re-run
`scripts/setup-host.sh`, menu item 3).

**Added to `libvirt`/`kvm` but still "permission denied"**
Group changes apply to new logins only. Log out and back in, or `newgrp libvirt`
in the current terminal.

**`SHA-256 mismatch`** (onedrive-create-vm)
The download is corrupt or not the file you expected. It was deleted; run the
command again. If you passed `--iso-sha256`, double-check the value.
**`no published SHA-256`**: Microsoft publishes none for the IoT LTSC ISOs.
Compare the printed hash with one you trust, then add `--accept-unverified-iso`.

**`Secure Boot firmware not found` / virt-install firmware errors**
Windows 11 needs OVMF with Secure Boot (`edk2-ovmf` on Fedora, `ovmf` on
Debian) and `swtpm`. `scripts/setup-host.sh` installs both; its self-test
checks the firmware file. `onedrive-create-vm` already retries with explicit
OVMF paths when auto-selection fails.

**`domain 'win-onedrive' already exists`**
`onedrive-create-vm` never overwrites a VM. Use `--name other-name`, or delete
the old one: `virsh -c qemu:///system undefine win-onedrive --nvram --remove-all-storage`.

## OneDrive in the VM

**OneDrive is installed but won't launch**
Usually the policy *Prevent the usage of OneDrive for file storage*
(`DisableFileSyncNGSC`), often set by debloat scripts. Run **`odfix`**: it
removes the policy (machine and user level), relaunches OneDrive and reports.
`odfix --reinstall` reinstalls the Microsoft-signed client.
By hand (not on Home editions): `gpedit.msc` → *Computer Configuration >
Administrative Templates > Windows Components > OneDrive* → *Prevent the usage
of OneDrive for file storage* = **Not Configured**, then sign out and in.

**`odfix`: guest agent not responding**
The VM is still booting, or the virtio guest tools are missing. Wait a minute
and retry; otherwise install `virtio-win-guest-tools.exe` from the virtio CD.

**`odpair`: "OneDrive is not signed in yet"**
Open the VM (`odvm`), sign in to OneDrive, wait until its folder exists, then
run `odpair` again.

**`odpair`: "not connected after 2 min"**
Host firewall. Fedora: `sudo firewall-cmd --zone=libvirt --list-services`
must include `syncthing` (`scripts/setup-host.sh` adds it). ufw:
`sudo ufw allow from 192.168.122.0/24 to any port 22000 proto tcp`.

## Android (Waydroid)

**Android has no network**
Firewall. firewalld: `sudo firewall-cmd --zone=trusted --add-interface=waydroid0 --permanent && sudo firewall-cmd --reload`.
ufw: allow DNS/DHCP on `waydroid0` and routing (`install-waydroid.sh` does
both). If `sudo iptables -S FORWARD` starts with `-P FORWARD DROP` (Docker
does this): `sudo iptables -P FORWARD ACCEPT` (not persistent).

**Black screen on an NVIDIA machine**
Waydroid should fall back to software rendering on its own. If it doesn't:
`install-waydroid.sh --software-render`. Hybrid laptops: `--pin-gpu`.

**`this kernel has no binder support`**
You run a kernel without binder (some custom kernels). Boot your
distribution's standard kernel; Fedora and Debian kernels have it.

**"Device is not Play Protect certified"** (GAPPS)
Register the Android ID: steps in [optional-apps.md](optional-apps.md#android-apps-waydroid).

**`Android share: mounted but no session (stale)`** in `odst`
The Android session ended while `~/OneDrive` was still mounted into it. Run
`odax` (it unmounts cleanly). Never delete `~/.local/share/waydroid` while
something is mounted inside it: you would delete your OneDrive files.
`install-waydroid.sh --uninstall` refuses to.

**X11: the Android window closes at once**
`cage` is missing or failed: `cat $XDG_RUNTIME_DIR/onedrive-android.log`.

## Logs

- Host Syncthing: `journalctl --user -u syncthing -e`
- libvirt: `journalctl -u virtqemud -e` (Fedora) / `-u libvirtd` (Debian)
- VM console: `odvm`; inside the VM: `C:\onedrive-linux\onedrive-linux.log`
- Waydroid: `waydroid log`, `journalctl -u waydroid-container -e`
