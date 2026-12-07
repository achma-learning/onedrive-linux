# onedrive-linux

> Your university OneDrive as a normal folder on Linux (`~/OneDrive`), synced
> both ways, even when your university blocks every Linux OneDrive app.

**Quick start:** 1. `./install.sh` · 2. `onedrive-create-vm`, sign in, `odpair` · 3. `onedrive`: the folder opens and stays in sync.

[![shellcheck](https://github.com/achma-learning/onedrive-linux/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/achma-learning/onedrive-linux/actions/workflows/shellcheck.yml)

## What it is

A set of Bash commands for Fedora and Debian. They build a small Windows VM
that runs only Microsoft's **official** OneDrive app (which your tenant
allows), and mirror its folder to `~/OneDrive` with Syncthing. The folder is
real: open, edit and save offline with the VM off; changes go up the next
time the VM runs. The VM is created unattended, so you never click through
Windows Setup.

```mermaid
flowchart LR
    cloud[("☁️ OneDrive<br/>(Microsoft 365 Education)")]
    subgraph vm ["Windows VM (KVM/libvirt)"]
        od["Official OneDrive client<br/>Files On-Demand OFF"]
        stw["Syncthing"]
        od <--> stw
    end
    subgraph host ["Linux host (Fedora / Debian)"]
        sth["Syncthing"]
        dir[/"~/OneDrive<br/>usable with the VM off"/]
        cmds["onedrive · ods · odst · odx"]
        sth <--> dir
        cmds -.->|"virsh + Syncthing API"| sth
    end
    cloud <==>|HTTPS| od
    stw <==>|"22000/tcp, libvirt network"| sth
```

## Install & run

You need: an x86_64 PC with VT-x/AMD-V on in the BIOS, Fedora or Debian 12+,
about **2 × your OneDrive size** of free disk (the VM keeps a second copy),
4 GB of RAM for the VM while it runs, and a Windows licence (check your
university's Azure Dev Tools for Teaching).

```bash
git clone https://github.com/achma-learning/onedrive-linux.git
cd onedrive-linux
./install.sh             # host setup (KVM, libvirt, Syncthing...), commands, launchers
# log out and back in once (libvirt group)

onedrive-create-vm       # pick an edition; Windows installs itself (30-60 min)
odvm                     # VM window: sign in to OneDrive with your university account
odpair                   # pairs Syncthing between the VM and Linux
onedrive                 # VM in the background + live sync, ~/OneDrive opens
```

`./install.sh --dry-run` and `onedrive-create-vm --dry-run` show what they
would do without changing anything. The default edition is **Windows 11 IoT
Enterprise LTSC 2024** (updates until 2034, almost no bloat). Its ISO comes
from a third-party mirror and must match a SHA-256 hash; Microsoft publishes
none, so you confirm with `--accept-unverified-iso` or bring your own ISO with
`--iso`. Details and the manual route: [docs/windows-vm-setup.md](docs/windows-vm-setup.md).

## Usage

**Typical day:** work in `~/OneDrive` with the VM off, then run `ods` before
you leave. Or run `onedrive` in the morning and `odx` at night.

| Command | Alias | What it does |
|---|---|---|
| `onedrive [SUBPATH]` | | Start the VM headless with live sync, open the folder at once. VM stays on. |
| `onedrive-open [SUBPATH]` | `odo` | Open the local folder only (no VM). `odo -p` prints the path. |
| `onedrive-sync` | `ods` | One sync round, then shut the VM down if this run started it. |
| `onedrive-status` | `odst` | VM, guest agent, Syncthing connection, what is left to sync. |
| `onedrive-stop` | `odx` | Shut the VM down cleanly (`--force` = pull the plug). |
| `onedrive-vm` | `odvm` | Open the VM's window (sign-in, maintenance). |
| `onedrive-create-vm` | | Build the Windows VM unattended (4 editions). |
| `onedrive-pair` | `odpair` | Pair Syncthing on both sides (run after the OneDrive sign-in). |
| `onedrive-fix` | `odfix` | Repair "OneDrive installed but won't launch" inside the VM. |
| `onedrive-android` | `oda` | Optional: start Android apps with `~/OneDrive` inside. |
| `onedrive-android-stop` | `odax` | Optional: stop Android and unmount the share. |

Every command has `--help` and sends desktop notifications. Launchers are
installed for your app menu, and i3 users get key bindings in
[`i3/onedrive.conf`](i3/onedrive.conf). Settings:
`~/.config/onedrive-linux.conf` (documented in
[`config/onedrive-linux.conf.example`](config/onedrive-linux.conf.example)).

How `ods` decides that a sync is finished, when it can't see inside
OneDrive: [docs/sync-detection.md](docs/sync-detection.md).

### Optional extras

Both are off unless you say yes: [docs/optional-apps.md](docs/optional-apps.md).

- **Office apps** (`scripts/install-artcraft.sh`): WordCraft, DeckCraft,
  GridCraft and PdfCraft open `.docx`, `.pptx`, `.xlsx` and `.pdf` files
  natively. They're alpha-quality, checksum-verified AppImages.
- **Android apps** (`scripts/install-waydroid.sh`, or `./install.sh
  --with-waydroid`): Waydroid in one window, X11/i3 included, with
  `~/OneDrive` inside Android. About 2 GB of RAM while it runs.

## What's new

**v2.0.0**: the Windows VM now builds itself (4 editions, unattended), plus
`odpair`, `odfix`, and optional office and Android apps.
[Full changelog →](./CHANGELOG.md)

## Why I built this

Every Linux OneDrive client (`rclone`, abraunegg's `onedrive`, `onedriver`) is
a "third-party app", and my university's tenant blocks them with *"Need admin
approval"*. The official Windows client is a Microsoft app, so it's allowed
(checked on an unmanaged Windows 11 PC; if that works for your account, this
will too). So the official client got a tiny Windows box to live in.

## FAQ

- **Is it allowed?** It only uses Microsoft's official client, signed in as
  you, on a Windows install you own, like your own laptop would. Check your
  university's acceptable-use policy if you're unsure.
- **My tenant allows rclone. Do I need this?** No. `rclone bisync` with a
  OneDrive remote is lighter. This project is for tenants that block it.
- **Something's wrong.** Run `odst` first, then see
  [docs/troubleshooting.md](docs/troubleshooting.md).
- **Uninstall:** `~/.local/share/onedrive-linux/uninstall.sh` (add `--purge`
  for the config). It never touches the VM, Syncthing, packages or your files.

## License

MIT, see [`LICENSE`](./LICENSE). Parts of the host setup are adapted from
[linutil](https://github.com/ChrisTitusTech/linutil) (MIT), see [`NOTICE`](./NOTICE).

## See also

- [`CONTEXT.md`](./CONTEXT.md): for AI assistants joining the project
- [`CHANGELOG.md`](./CHANGELOG.md): what shipped when
- [`docs/`](./docs): VM setup, sync detection, optional apps, troubleshooting
