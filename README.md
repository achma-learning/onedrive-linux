# onedrive-linux

Full local copy and **two-way sync of a university OneDrive (Microsoft 365
Education) on Linux** (Fedora or Debian), even when the tenant **blocks
third-party apps**. It works by running the *official* OneDrive client in a
minimal Windows VM and mirroring its folder to the host with Syncthing.

[![shellcheck](https://github.com/achma-learning/onedrive-linux/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/achma-learning/onedrive-linux/actions/workflows/shellcheck.yml)

## Why this exists

Every native Linux OneDrive client (`rclone`, abraunegg's `onedrive`,
`onedriver`, …) is an OAuth "third-party app". Many university tenants disable
user consent for those, so sign-in stops with:

> **Need admin approval:** *app* needs permission to access resources in your
> organization that only an admin can grant.

The **official Windows OneDrive client is a first-party Microsoft app**, so it
is allowed. (This was checked on an unmanaged Windows 11 PC; if that works for your
account, this project will too.) So we give it a tiny Windows box to live in.

## Architecture

```mermaid
flowchart LR
    cloud[("☁️ OneDrive<br/>(Microsoft 365 Education)")]
    subgraph vm ["Windows 10 IoT LTSC VM (KVM/libvirt)"]
        od["Official OneDrive client<br/>Files On-Demand OFF"]
        vmdir[/"C:\Users\you\OneDrive - Univ"/]
        stw["Syncthing"]
        od <--> vmdir <--> stw
    end
    subgraph host ["Linux host (Fedora / Debian)"]
        sth["Syncthing<br/>(user service)"]
        dir[/"~/OneDrive<br/>always usable, even with the VM off"/]
        cmds["onedrive · odo · odvm<br/>ods · odst · odx"]
        sth <--> dir
        cmds -.->|"virsh + Syncthing REST API"| sth
    end
    cloud <==>|HTTPS| od
    stw <==>|"LAN 22000/tcp<br/>(libvirt network)"| sth
```

- `~/OneDrive` is a **real folder** on the host: open, edit and save offline.
- The VM only runs when you need it (`onedrive` for live sync, `ods` for one
  round, which shuts the VM down afterwards).
- Nothing is mounted over the network, so there are no FUSE stalls.

## Quick start

### Fedora

```bash
git clone https://github.com/achma-learning/onedrive-linux.git
cd onedrive-linux
./install.sh          # dnf: @virtualization virt-viewer jq libnotify syncthing
# log out and back in (libvirt group)
```

### Debian (12+)

```bash
git clone https://github.com/achma-learning/onedrive-linux.git
cd onedrive-linux
./install.sh          # apt: libvirt/QEMU, virt-viewer, jq, libnotify-bin, curl
                      #      + official Syncthing repo (stable-v2)
# log out and back in (libvirt group)
```

`install.sh --dry-run` shows everything it would do; `--no-deps` skips
packages/services. It is idempotent: re-run it to update.

### Then

1. Build the VM: **[docs/windows-vm-setup.md](docs/windows-vm-setup.md)**
   (about an hour, mostly Windows installing itself).
2. Host Syncthing (<http://127.0.0.1:8384>): add the VM device, share
   `~/OneDrive` with folder ID `onedrive`, *Send & Receive*.
3. `~/.config/onedrive-linux.conf`: set `VM_DEVICE_ID="…"`.
4. `odst` to check, then `onedrive` or `ods`.

## Commands

| Command | Alias | What it does |
|---|---|---|
| `onedrive [SUBPATH]` | (none) | Start the VM **headless** (OneDrive + live sync) and open the local folder right away. Notifies when live sync is connected. VM stays on. `--no-open` = VM + sync only. |
| `onedrive-open [SUBPATH]` | `odo` | Open the **local folder only** (no VM). `-p` prints the path: `cd "$(odo -p Courses)"`. |
| `onedrive-vm` | `odvm` | Start the VM and open its **window** (virt-viewer) for setup/maintenance. |
| `onedrive-sync` | `ods` | **One sync round**, then shut the VM down if this run started it. `--keep` leaves it on; `--quiet-secs N`, `--max-wait N`. |
| `onedrive-status` | `odst` | VM state, Syncthing connection, folder state, what each side still needs, last synced file. |
| `onedrive-stop` | `odx` | Shut the VM down cleanly (waits up to 2 min). `--force` = hard power-off. |

All commands have `--help`, send desktop notifications (if `notify-send`
exists) and also print to the terminal. Desktop launchers are installed for
**OneDrive**, **OneDrive (local only)**, **OneDrive VM** and **OneDrive Sync**;
an i3 snippet is in [`i3/onedrive.conf`](i3/onedrive.conf).

**Typical day:** work in `~/OneDrive` all day with the VM off, run `ods`
before leaving. Or run `onedrive` in the morning and `odx` at night.

`ods` never shuts down a VM it did not start. If `onedrive` (or you) started
it, it stays running after the round.

## Configuration

`~/.config/onedrive-linux.conf` (bash syntax; created from
[`config/onedrive-linux.conf.example`](config/onedrive-linux.conf.example)):

| Key | Default | Meaning |
|---|---|---|
| `VM` | `win-onedrive` | libvirt domain name |
| `LIBVIRT_URI` | `qemu:///system` | libvirt connection |
| `ONEDRIVE_DIR` | `$HOME/OneDrive` | local copy |
| `FOLDER_ID` | `onedrive` | Syncthing folder ID (same on host and VM) |
| `VM_DEVICE_ID` | *(empty)* | **required**: the VM's Syncthing device ID |
| `ST_URL` | `http://127.0.0.1:8384` | host Syncthing GUI/API |
| `ST_API_KEY` | *(auto)* | empty = read from Syncthing's `config.xml` |
| `ST_INSECURE` | `0` | `1` = accept self-signed HTTPS GUI cert |
| `QUIET_SECS` | `180` | settle window for `ods` |
| `MAX_WAIT` | `3600` | `ods` gives up after this (VM left running) |
| `POLL_SECS` | `10` | poll interval |
| `NET_IDLE_KBPS` | `64` | VM traffic above this = "still busy" (`0` = off) |
| `SHUTDOWN_TIMEOUT` | `120` | graceful shutdown wait |
| `NOTIFY_ICON` | `folder-remote` | notification icon |

`ONEDRIVE_LINUX_CONF=/path/to/file` selects another config.

## How `ods` knows the sync is done

The host can see Syncthing but not OneDrive. So `ods` polls the host's
Syncthing REST API every `POLL_SECS`:

| Endpoint | Used for |
|---|---|
| `GET /rest/system/connections` | is the VM's device connected? |
| `POST /rest/db/scan?folder=ID` | one rescan right after connecting |
| `GET /rest/db/status?folder=ID` | `state`, `needTotalItems`, `globalFiles/Bytes/Deleted`, `sequence` |
| `GET /rest/db/completion?folder=ID&device=VM` | VM `completion` %, `needItems` |
| `GET /rest/stats/folder` | `lastFile.at` |

These values form a **signature**. The round is finished when:

1. the host folder is `idle` with `needTotalItems == 0`,
2. the VM's completion is `100` %,
3. the VM is connected, **and**
4. the signature has not changed for `QUIET_SECS` **and** the VM's network
   traffic (from `virsh domstats`) stayed below `NET_IDLE_KBPS`.

Point 4 is the trick. OneDrive pulling cloud changes into the VM looks to
Syncthing like "nothing happening" until each file lands. The quiet window,
together with the VM's NIC counters, catches that. On timeout (`MAX_WAIT`) you get
a critical notification and the VM is **left running** so nothing is cut off.

### Known limits

- **The host can't see OneDrive's own upload queue.** When Syncthing reports
  100 %, your edits are on the VM's disk, but OneDrive may still be uploading
  them. The network check usually covers this. If the VM is shut down
  mid-upload anyway, **no data is lost**: OneDrive resumes on the next boot.
- **Changes from the web reach the host only while the VM runs** (`onedrive`
  or `ods`).
- **Two conflict styles:** Syncthing makes `*.sync-conflict-*`, OneDrive makes
  `file-PCNAME.ext`. Avoid editing the same file on the host and on the web at
  the same time.
- **Windows filename rules apply** (`: * ? " < > |`, case-only duplicates…); see
  [troubleshooting](docs/troubleshooting.md).
- Disk: the data exists twice on the host (`~/OneDrive` + inside the VM image).

## Alternative: rclone bisync (if your tenant allows it)

If `rclone config` → *onedrive* → sign-in works **without** "admin approval",
you don't need a VM at all:

```bash
rclone config                 # create remote "uni" (type onedrive, OneDrive for Business)
rclone bisync uni: ~/OneDrive --resync      # first run only
rclone bisync uni: ~/OneDrive               # then periodically (systemd timer / cron)
```

That's lighter, but it only works if the tenant permits third-party apps.
This project exists for the tenants that don't.

## FAQ

- **Is this allowed by my university?** It uses only Microsoft's official
  client, signed in as you, on a Windows install you own, the same as using your
  own Windows laptop. Check your institution's acceptable-use policy if unsure.
- **Can I work while the VM is off?** Yes, that's the point.
- **How much RAM does it cost?** About 3 GB while the VM runs, nothing when it is off.
- More: **[docs/troubleshooting.md](docs/troubleshooting.md)**

## Uninstall

```bash
~/.local/share/onedrive-linux/uninstall.sh            # keeps config and ~/OneDrive
~/.local/share/onedrive-linux/uninstall.sh --purge    # also removes the config
```

The VM, Syncthing, packages and your files are never touched.

## License

[MIT](LICENSE)
