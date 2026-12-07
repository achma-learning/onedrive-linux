# Windows VM setup (checklist)

The VM has a single job: run the **official OneDrive client** (which your
university tenant allows) plus **Syncthing**, and mirror the OneDrive folder to
the Linux host. Nothing else. Work through the boxes in order.

> Disk space: the VM holds a **second full copy** of your OneDrive (Files
> On-Demand is off). Plan for *OneDrive size × 2* on the host in total.

---

## 1. Get the pieces

- [ ] **Windows 10 IoT Enterprise LTSC 2021** ISO, English or your language.
      - Gets security updates until **January 2032**, has no Store or bundled
        consumer apps, and so needs very little debloating.
      - Needs a **valid licence**. Check your university's **Azure Dev Tools for
        Teaching** (Education portal) first: many universities give students
        Windows Enterprise/LTSC keys there.
      - Alternative: **Windows 11 IoT Enterprise LTSC 2024** (support to 2034).
        It needs UEFI + Secure Boot + TPM 2.0, so add `--boot uefi --tpm
        emulator` (package `swtpm`) to the command below.
- [ ] **virtio-win drivers ISO** (stable):
      <https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso>
- [ ] Host prepared with `./install.sh` (libvirt, Syncthing, group membership;
      log out and back in once).

## 2. Create the VM

Sizes: **2 vCPU, 3 GB RAM**, disk = **OneDrive size + 20 GB** (thin qcow2,
so it only uses what is written). Example for a 100 GB OneDrive:

```bash
sudo mv ~/Downloads/Win10_IoT_LTSC_2021.iso ~/Downloads/virtio-win.iso /var/lib/libvirt/images/

virt-install --connect qemu:///system \
  --name win-onedrive \
  --os-variant win10 \
  --vcpus 2 --cpu host-passthrough \
  --memory 3072 \
  --disk path=/var/lib/libvirt/images/win-onedrive.qcow2,size=120,format=qcow2,bus=virtio,discard=unmap \
  --cdrom /var/lib/libvirt/images/Win10_IoT_LTSC_2021.iso \
  --disk path=/var/lib/libvirt/images/virtio-win.iso,device=cdrom \
  --network network=default,model=virtio \
  --graphics spice --video qxl \
  --noautoconsole

virt-viewer --connect qemu:///system --wait win-onedrive   # or: odvm --no-start
```

- [ ] During Windows Setup, at *"Where do you want to install Windows?"*, click
      **Load driver** → browse the virtio CD → `viostor\w10\amd64`. The disk
      appears.
- [ ] Prefer a **local account** (no Microsoft account needed for Windows itself).
      On LTSC you can skip the network during setup.
- [ ] After first boot, run **`virtio-win-guest-tools.exe`** from the virtio CD.
      It installs the network, balloon, display drivers, the SPICE agent and the
      **QEMU guest agent** (lets `virsh shutdown` work reliably).
- [ ] Check the guest-agent channel exists (recent `virt-install` adds it
      automatically): `virsh -c qemu:///system dumpxml win-onedrive | grep guest_agent`.
- [ ] Optional: `virsh -c qemu:///system autostart win-onedrive` boots the VM
      with the host. You normally **don't** want this: `onedrive` / `ods` start
      it on demand.
- [ ] Use the VM name `win-onedrive`, or set `VM=` in `~/.config/onedrive-linux.conf`.

## 3. Inside Windows: base settings

- [ ] **Windows Update**: run it until there is nothing left, then reboot.
- [ ] **Auto-login**: `Win+R` → `netplwiz` → untick *"Users must enter a user
      name and password…"* → enter the password. (On some builds the checkbox
      is hidden until you set `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device\DevicePasswordLessBuildVersion` = `0`.)
- [ ] **Power**: Control Panel → Power Options → *"Choose what the power
      buttons do"* → **When I press the power button: Shut down**. This makes
      `odx` / ACPI shutdown work.
- [ ] Never sleep, no hibernation (saves 3 GB of disk), from an admin terminal:
      ```
      powercfg /change standby-timeout-ac 0
      powercfg /h off
      ```
- [ ] **Storage Sense: off** (Settings → System → Storage). It could turn local
      files back into cloud-only placeholders.
- [ ] Network profile **Private** (Settings → Network → Ethernet → Private),
      so the Windows firewall lets Syncthing talk to the host.

## 4. OneDrive

- [ ] Start OneDrive and sign in with your **university account**.
- [ ] If asked *"Stay signed in to all your apps"*, **untick "Allow my
      organization to manage my device"** and choose **"No, sign in to this
      app only"**. Otherwise the VM may get enrolled in Intune/MDM and receive
      policies you don't want.
- [ ] Keep the default folder, typically `C:\Users\<you>\OneDrive - <University>`.
- [ ] **Files On-Demand OFF**, so every file really exists on disk (Syncthing
      can only mirror real files):
      - OneDrive Settings → Sync and back up → Advanced settings →
        **Download all files now** (or untick *Files On-Demand* on older builds), **and/or**
      - right-click the OneDrive root folder → **Always keep on this device**
        (pins everything, including future files).
      - If the toggle is missing, set the policy from an admin terminal:
        ```
        reg add "HKLM\SOFTWARE\Policies\Microsoft\OneDrive" /v FilesOnDemandEnabled /t REG_DWORD /d 0 /f
        ```
        and restart OneDrive.
- [ ] Wait for the initial download to finish (cloud icon: *Up to date*).
      Every file should show a solid green check.

## 5. Syncthing in the VM

Pick one:

- **SyncTrayzor** (tray icon + embedded Syncthing). The original project is
  unmaintained, so use the maintained fork (GermanCoding/SyncTrayzor) and enable
  *Start on login*. **Or:**
- **Syncthing Windows Setup** (Bill Stewart's installer). Choose
  *"start at logon for current user"* (not as a service: it must run as the
  same user as OneDrive).

Then:

- [ ] Note the VM's **device ID** (Actions → Show ID) and put it in the host
      config: `VM_DEVICE_ID="XXXXXXX-…"` in `~/.config/onedrive-linux.conf`.
- [ ] Add the **host** as a remote device (host's ID: host GUI → Actions →
      Show ID). In its *Advanced* tab set **Addresses** to
      `tcp://192.168.122.1:22000, dynamic` (the host's address on libvirt's
      default network). The VM then dials the host directly.
- [ ] On the host, accept the VM device. (Fedora: `install.sh` already opened
      the Syncthing port in the firewalld `libvirt` zone. Other firewalls:
      allow TCP 22000 from `192.168.122.0/24`.)
- [ ] Share the **OneDrive folder** between both:
      - Host: `~/OneDrive`, VM: `C:\Users\<you>\OneDrive - <University>`
      - **Same folder ID on both sides**: `onedrive` (or set `FOLDER_ID=`)
      - Folder type **Send & Receive** on both sides
- [ ] Copy the repo's `syncthing/stignore` to **`.stignore` in the VM's
      OneDrive folder root** too (`install.sh` put it on the host side; ignore
      patterns are not synced between devices).
- [ ] **No file versioning on the VM side.** `.stversions` would sit inside
      the OneDrive folder and be uploaded to the cloud. Versioning on the
      **host** side (e.g. *Trash Can*) is a good safety net.
- [ ] Optional: in the VM, disable *Global Discovery* and *Relaying*. Only the
      local link to the host is needed.

Syncthing's `.stfolder` marker (and the `.stignore` file) inside the VM's
OneDrive folder **will be uploaded to OneDrive**. They are tiny and harmless;
other devices just see them.

## 6. Debloat: carefully

LTSC is already lean. If you run a debloat script, **do NOT remove**:

- **Microsoft Edge WebView2 Runtime**: the OneDrive sign-in window is built on it.
- **Credential Manager** and **Web Account Manager / AAD Broker plugin**
  (`Microsoft.AAD.BrokerPlugin`): they store the OneDrive login token.
  Removing them means endless sign-in loops.
- **Windows Update**: an internet-facing VM signed into your university
  account must keep getting security fixes.

Safe to trim: Cortana/search indexing (`services.msc` → *Windows Search* →
Disabled), telemetry levels, visual effects (*Adjust for best performance*),
startup apps other than OneDrive + Syncthing.

## 7. Test

On the host:

```bash
odst          # VM state, Syncthing connected?, folder state, completion
ods           # full round: boot VM → sync → shut it down
onedrive      # VM headless + live sync, folder opens immediately
```

## Conflicts: know the two flavours

| Who detects it | What you get |
|---|---|
| Syncthing (host ⇄ VM) | `name.sync-conflict-YYYYMMDD-HHMMSS-DEVICE.ext` |
| OneDrive (VM ⇄ cloud) | `name-PCNAME.ext` (the Windows computer name) |

Both keep both versions; nothing is silently lost. Avoid editing **the same
file on the host and on the web/another device at the same time**, especially
while the VM is off: the two edits only meet at the next sync.
