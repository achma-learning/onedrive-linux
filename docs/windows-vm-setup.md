# Windows VM setup

The VM has one job: run the **official OneDrive client** (which your
university tenant allows) plus **Syncthing**, and mirror the OneDrive folder to
the Linux host. `onedrive-create-vm` builds it for you; this page explains what
it does, which edition to pick, and the manual route.

> **Disk space:** the VM holds a **second full copy** of your OneDrive (Files
> On-Demand is off). Plan for *OneDrive size × 2* on the host in total. The VM
> disk is `max(edition minimum, OneDrive size + 20 GB)`, thin qcow2.

## 1. Pick an edition

| `--edition` | Windows | Security updates | ISO | TPM |
|---|---|---|---|---|
| `win10-iot-ltsc` | 10 IoT Enterprise LTSC 2021 | until Jan 2032 | auto-download | none |
| **`win11-iot-ltsc`** (default) | 11 IoT Enterprise LTSC 2024 | until Oct 2034 | auto-download | optional (`--no-tpm`) |
| `win11-ent` | 11 Enterprise | per release (24-36 months) | `--iso` required | required |
| `win11-pro` | 11 Pro | rolling (annual feature updates) | `--iso` required | required |

Sizes and minimums live in `lib/editions.sh` (`edition_load`).

**Which one?** `win11-iot-ltsc`: longest support, no Store or consumer apps, so
almost nothing to debloat. `win10-iot-ltsc` if your CPU or RAM is tight (it
runs in 3 GB). Note that plain *Windows 10 Enterprise LTSC 2021* (not IoT)
ends in **January 2027**; the IoT edition is the one supported to 2032. Use
Enterprise/Pro only if that's what your licence covers.

**Licence:** every edition needs a valid licence. Check your university's
**Azure Dev Tools for Teaching** portal first. This project never includes or
downloads product keys or activation tools; Setup simply runs without a key.

## 2. Create it (automatic)

```bash
onedrive-create-vm                          # menu
onedrive-create-vm --edition win11-iot-ltsc --accept-unverified-iso
onedrive-create-vm --edition win11-pro --iso ~/Downloads/Win11_Pro.iso
onedrive-create-vm --edition win10-iot-ltsc --dry-run   # show the plan only
```

What happens, in order:

1. **ISO.** IoT editions are downloaded over HTTPS only (every redirect too)
   into `~/.local/share/onedrive-linux/iso/`, from a **third-party mirror**
   (`dl.bobpony.com`, URLs in `lib/editions.sh`): Microsoft only hands these
   ISOs out through licensed channels. If you have the ISO from your
   university or Microsoft, prefer `--iso PATH`. **Integrity is mandatory:** the
   SHA-256 is compared with the value in `lib/editions.sh` or `--iso-sha256`.
   A mismatch deletes the file and stops. Microsoft publishes **no** hash for
   these files, so the built-in values are empty: the command prints the
   computed hash and refuses unless you pass `--accept-unverified-iso`
   (compare it with a hash you trust first). The virtio-win ISO is downloaded
   the same way, or pass `--virtio-iso`.
2. **Image.** `wiminfo` lists the images in the ISO and picks the right
   edition (`--image-index` to override).
3. **Account.** You type a Windows user name and password (`read -s`, twice).
   The password is never written to the config.
4. **Answer file.** `templates/autounattend.xml` is filled in (locale,
   keyboard and time zone taken from the host; defaults fr-FR / fr /
   Africa/Casablanca) and put on a small ISO together with the guest scripts.
5. **virt-install** with q35, virtio disk and network, SPICE, the guest-agent
   channel, UEFI (+ Secure Boot and TPM 2.0 for Windows 11). If the firmware
   auto-selection fails it retries with explicit OVMF paths.
6. **Windows Setup** runs unattended, then `templates/postinstall.ps1` runs at
   the first auto-login. It installs, in order: virtio guest tools (QEMU guest
   agent), power settings (power button = shut down, no sleep or hibernation,
   Storage Sense off, network Private), WebView2 if missing, the OneDrive
   policy fix, **OneDrive per-machine** (refused unless the Authenticode
   signature is valid and by Microsoft Corporation), Files On-Demand **off**,
   **Syncthing** (current user, at logon), and two repair tasks that relaunch
   OneDrive if a policy disabled it.
7. The command polls the guest agent for `C:\onedrive-linux\READY` (up to
   90 min), ejects the install media and **deletes the generated ISO/XML that
   contain the password**. `postinstall.ps1` also deletes Windows' own copies
   of the answer file (`Panther`).

Then: `odvm` → sign in to OneDrive with your university account → `odpair`.

> **Sign-in tip:** if asked *"Stay signed in to all your apps"*, untick
> *"Allow my organization to manage my device"* and choose *"No, sign in to
> this app only"*, or the VM may get enrolled in Intune/MDM.

> **Auto-login stores the password in the VM's registry** (that's how Windows
> auto-login works). The VM is only reachable from your host, but use a
> password you don't use anywhere else.

## 3. Manual route (`--manual`)

`onedrive-create-vm --manual` creates the same VM without an answer file. You
click through Setup in `odvm`:

- At *"Where do you want to install Windows?"* → **Load driver** → virtio CD →
  `viostor\w10\amd64` (Windows 10) or `viostor\w11\amd64` (Windows 11).
- Create a **local account**. On Windows 11 Pro/Enterprise without network,
  use *"I don't have internet"* if offered.
- After the first login, open an admin PowerShell and run the guest scripts
  from the extra CD (label `ODL_SCRIPTS`, usually `D:` or `E:`):
  `powershell -ExecutionPolicy Bypass -File D:\onedrive-linux\postinstall.ps1`
- It copies itself to `C:\onedrive-linux`, does the same steps as above and
  reboots. `odst` shows *Guest agent: responding* once the guest tools are in.

## 4. Debloat (only if you must)

LTSC editions need nothing. On **Pro** you may remove Store apps, Copilot and
widgets. Whatever script you use, **never remove**:

- **Microsoft Edge WebView2 Runtime**: the OneDrive sign-in window uses it.
- **Credential Manager** and **Web Account Manager / AAD Broker plugin**: they
  hold the OneDrive token. Removing them means endless sign-in loops.
- **Windows Update**: an internet-facing VM signed into your account needs
  security fixes.

And **never set** the `DisableFileSyncNGSC` policy (many debloat scripts do):
it stops OneDrive from starting. If it happened anyway, run `odfix`.

## 5. Test

```bash
odst          # VM, guest agent, OneDrive process, Syncthing, completion
ods           # one round: boot VM → sync → shut it down
onedrive      # VM headless + live sync, the folder opens immediately
```

## Conflicts: know the two flavours

| Who detects it | What you get |
|---|---|
| Syncthing (host ⇄ VM) | `name.sync-conflict-YYYYMMDD-HHMMSS-DEVICE.ext` |
| OneDrive (VM ⇄ cloud) | `name-PCNAME.ext` (the Windows computer name) |

Both keep both versions; nothing is silently lost. Avoid editing **the same
file on the host and on the web at the same time**, especially while the VM is
off: the two edits only meet at the next sync.
