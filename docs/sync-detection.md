# How `ods` knows the sync is done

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

## Known limits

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
  [troubleshooting](troubleshooting.md).
- Disk: the data exists twice on the host (`~/OneDrive` + inside the VM image).
