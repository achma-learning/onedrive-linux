# Optional apps

Neither of these is needed for OneDrive sync. Both are off unless you ask.

## Office apps for your OneDrive files

`scripts/install-artcraft.sh` installs four open-source editors from the
ArtCraft "Crafting Apps" family, which open Microsoft formats natively:

| App | Opens | Key |
|---|---|---|
| WordCraft | `.docx` | `word` |
| DeckCraft | `.pptx` | `deck` |
| GridCraft | `.xlsx` | `grid` |
| PdfCraft | `.pdf` | `pdf` |

```bash
~/.local/share/onedrive-linux/scripts/install-artcraft.sh               # all four
~/.local/share/onedrive-linux/scripts/install-artcraft.sh --only word,pdf
~/.local/share/onedrive-linux/scripts/install-artcraft.sh --set-defaults # default apps for those types
~/.local/share/onedrive-linux/scripts/install-artcraft.sh --uninstall
```

- They are **alpha quality**: keep the web Office (or the VM) for anything
  important.
- They are **not on Flathub** (checked against the Flathub API; the Flathub
  IDs in the script are empty). The script installs the official **AppImage**
  from the GitHub release, **verified against the release's
  `SHA256SUMS.txt`**, extracted into `~/.local/share/onedrive-linux/apps/`
  (no FUSE needed), with a launcher `onedrive-linux-<key>.desktop`.
- Snap only with `--snap`. Default-app associations only with
  `--set-defaults` or an interactive yes.

## Android apps (Waydroid)

`scripts/install-waydroid.sh` sets up [Waydroid](https://waydro.id) (Android in
a container) so Android-only apps can open your OneDrive files.

**Worth it** for an Android-only app (a study app, a reader, a scanner).
**Not worth it** for OneDrive itself (the VM syncs) or for banking apps (they
usually detect Waydroid and refuse). **RAM:** about 2 GB while running,
nothing when stopped: the container is started on demand, not at boot.

```bash
~/.local/share/onedrive-linux/scripts/install-waydroid.sh            # vanilla Android
~/.local/share/onedrive-linux/scripts/install-waydroid.sh --gapps    # with Google Play
oda      # start Android, ~/OneDrive appears as Internal storage/OneDrive
odax     # unmount the share, stop the session and the container
waydroid app install ~/Downloads/some-app.apk
```

What the installer does: checks that the kernel has **binder** (it never
builds or loads modules; Waydroid loads `binder_linux` itself), installs
`waydroid`, `cage` and `bindfs` (Fedora `dnf`, Silverblue `rpm-ostree`, Debian
14+ official repo, Debian 13 `trixie-backports`, older releases through the
`repo.waydro.id` script, which is downloaded and its SHA-256 shown before it
runs as root), runs `waydroid init` (`-s GAPPS` / `-s FOSS`), opens the
firewall for `waydroid0`, disables start at boot (`--autostart` keeps it),
installs a small root helper for mounting, and runs a self-test that also
checks the VM's `virbr0` network still works.

**X11 / i3:** Waydroid needs Wayland. On X11 `oda` runs
`cage -- waydroid show-full-ui`: one window with the full Android UI, and the
Android session starts inside it (that's why `oda` never runs
`waydroid session start` first). Without cage it falls back to weston's X11
backend. Multi-window mode only works in a real Wayland session.

**GPU:** Waydroid skips NVIDIA render nodes by itself. Hybrid Intel/AMD +
NVIDIA laptops use the Intel/AMD GPU (pin it with `--pin-gpu`). NVIDIA-only
machines fall back to software rendering automatically (slow). Old Intel GPUs
(before gen 9, e.g. Broadwell) use the `intel_hasvk` Vulkan driver, also
handled by Waydroid. `--software-render` forces software rendering for
debugging.

**The OneDrive share** is a `bindfs` mount (plain `mount --bind` if bindfs is
missing) of `~/OneDrive` onto `~/.local/share/waydroid/data/media/0/OneDrive`.
Android apps see the files as Android's `media_rw` user, so they can write;
new files are stored as your Linux user, so Syncthing syncs them. Editing the
same file at the same time in Android, on Linux and on the web can produce
conflict copies. `--no-share` (or `ANDROID_SHARE=0` in the config) turns it off.

**Passwords:** `oda`/`odax` need root to start the container and mount. From a
terminal `sudo` asks; from a launcher `pkexec` shows a dialog.
`install-waydroid.sh --passwordless` adds a sudoers rule for the helper file
only (`/usr/local/libexec/onedrive-linux/waydroid-helper`), which can do
nothing but those actions on your own folders.

Other flags: `--free-ram-on-close` (closing the window stops Android instead
of freezing it), `--reinit` (switch image type), `--uninstall` (asks before
deleting Android data; `--purge` deletes it without asking).

Google Play certification (GAPPS image), after the first `oda`:

```bash
sudo waydroid shell -- sh -c "sqlite3 /data/data/*/*/gservices.db 'select value from main where name = \"android_id\";'"
# register the number at https://www.google.com/android/uncertified, wait a few minutes, then:
odax && oda
```
