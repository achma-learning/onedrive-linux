# shellcheck shell=bash
# lib/editions.sh: Windows editions supported by onedrive-create-vm, their
# install media and their virt-install hardware profile. Sourced.
# shellcheck disable=SC2034  # ED_* globals are consumed by bin/onedrive-create-vm

EDITION_IDS=(win10-iot-ltsc win11-iot-ltsc win11-ent win11-pro)
EDITION_DEFAULT=win11-iot-ltsc

# --------------------------------------------------------------------------
# ISO integrity
# --------------------------------------------------------------------------
# The IoT LTSC ISOs below come from a third-party mirror (dl.bobpony.com) of
# Microsoft media. Their SHA-256 MUST be checked against a trustworthy source.
#
# Research (2026-12-07): Microsoft does NOT publish SHA-256 values for these
# exact files on any public page. They are distributed through Volume
# Licensing (VLSC), Visual Studio subscriptions and IoT OEM distributors only.
#   - Microsoft Q&A, "Windows 10 LTSC 2021 ISO hash verification":
#     https://learn.microsoft.com/en-us/answers/questions/1860459/windows-10-ltsc-2021-iso-hash-verification
#     (hashes are not listed on Microsoft's website; ask your licensing portal)
#   - Microsoft's public hash sheet for LTSC 2024 covers only the *Evaluation*
#     ISO, a different file:
#     https://cdn-dynmedia-1.microsoft.com/is/content/microsoftcorp/microsoft/final/en-us/microsoft-brand/documents/Windows11IoTEnterpriseLTSC2024EvalHashValues.pdf
# Community lists exist, but they are not an authoritative source, so the
# expected hashes are left EMPTY on purpose. onedrive-create-vm then prints the
# computed hash and refuses to continue without --accept-unverified-iso.
# If you obtain the official value (VLSC / Visual Studio "SHA256" column),
# paste it here or pass --iso-sha256.
#
# The byte sizes are what the mirror served on 2026-12-07 (HTTP HEAD). They
# only catch truncated/aborted downloads. They are NOT an integrity proof.

edition_load() {
  ED_ID=$1
  # common defaults
  ED_VCPUS=2
  ED_ISO_URL="" ED_ISO_FILE="" ED_ISO_SHA256="" ED_ISO_SIZE=""
  ED_TPM=1 ED_TPM_OPTIONAL=0 ED_RECOMMENDED=0 ED_ISO_REQUIRED=0
  case $ED_ID in
    win10-iot-ltsc)
      ED_NAME="Windows 10 IoT Enterprise LTSC 2021"
      ED_SUPPORT="Jan 2032"
      ED_FAMILY=win10 ED_OSVARIANT=win10
      ED_RAM_MB=3072 ED_MIN_RAM_MB=2048 ED_MIN_DISK_GB=40
      ED_TPM=0
      ED_EDITIONID=IoTEnterpriseS
      ED_IMAGE_NAME="Windows 10 IoT Enterprise LTSC"
      ED_ISO_URL="https://dl.bobpony.com/windows/10/en-us_windows_10_iot_enterprise_ltsc_2021_x64_dvd_257ad90f.iso"
      ED_ISO_FILE="en-us_windows_10_iot_enterprise_ltsc_2021_x64_dvd_257ad90f.iso"
      ED_ISO_SHA256=""            # not published by Microsoft, see above
      ED_ISO_SIZE=4851668992 ;;
    win11-iot-ltsc)
      ED_NAME="Windows 11 IoT Enterprise LTSC 2024"
      ED_SUPPORT="Oct 2034"
      ED_FAMILY=win11 ED_OSVARIANT=win11
      ED_RAM_MB=4096 ED_MIN_RAM_MB=4096 ED_MIN_DISK_GB=64
      ED_TPM_OPTIONAL=1          # IoT Enterprise LTSC has relaxed HW requirements
      ED_RECOMMENDED=1
      ED_EDITIONID=IoTEnterpriseS
      ED_IMAGE_NAME="Windows 11 IoT Enterprise LTSC"
      ED_ISO_URL="https://dl.bobpony.com/windows/11/26100.1.240331-1435.ge_release_CLIENT_ENTERPRISES_OEM_x64FRE_en-us.iso"
      ED_ISO_FILE="26100.1.240331-1435.ge_release_CLIENT_ENTERPRISES_OEM_x64FRE_en-us.iso"
      ED_ISO_SHA256=""            # not published by Microsoft, see above
      ED_ISO_SIZE=4501397504 ;;
    win11-ent)
      ED_NAME="Windows 11 Enterprise"
      ED_SUPPORT="per release (24-36 months)"
      ED_FAMILY=win11 ED_OSVARIANT=win11
      ED_RAM_MB=4096 ED_MIN_RAM_MB=4096 ED_MIN_DISK_GB=64
      ED_ISO_REQUIRED=1
      ED_EDITIONID=Enterprise
      ED_IMAGE_NAME="Windows 11 Enterprise" ;;
    win11-pro)
      ED_NAME="Windows 11 Pro"
      ED_SUPPORT="rolling (annual feature updates)"
      ED_FAMILY=win11 ED_OSVARIANT=win11
      ED_RAM_MB=4096 ED_MIN_RAM_MB=4096 ED_MIN_DISK_GB=64
      ED_ISO_REQUIRED=1
      ED_EDITIONID=Professional
      ED_IMAGE_NAME="Windows 11 Pro" ;;
    *)
      return 1 ;;
  esac
  # virtio-win driver sub-directory for this family (viostor\w11\amd64 …)
  ED_DRV=${ED_FAMILY/win/w}
}

edition_menu() {
  local i id
  printf 'Choose the Windows edition for the OneDrive VM:\n\n'
  printf '  #  %-16s %-38s %-28s %s\n' id Edition "Support ends" "ISO"
  for i in "${!EDITION_IDS[@]}"; do
    id=${EDITION_IDS[$i]}
    edition_load "$id"
    printf '  %d) %-16s %-38s %-28s %s%s\n' $((i + 1)) "$id" "$ED_NAME" "$ED_SUPPORT" \
      "$([[ -n $ED_ISO_URL ]] && echo auto-download || echo "your own --iso")" \
      "$( ((ED_RECOMMENDED)) && echo "  (recommended)")"
  done
  cat <<'EOF'

  Note: Windows 10 *Enterprise* LTSC 2021 (non-IoT) ends Jan 2027. Only the
  IoT edition is supported until Jan 2032. A valid licence is required for
  every edition (see docs/windows-vm-setup.md).
EOF
}

# --------------------------------------------------------------------------
# Secure Boot firmware fallback (when virt-install's firmware autoselect is
# too old or fails): pairs of CODE (with SB) and VARS (Microsoft keys enrolled)
# --------------------------------------------------------------------------
OVMF_SB_PAIRS=(
  "/usr/share/OVMF/OVMF_CODE_4M.secboot.fd:/usr/share/OVMF/OVMF_VARS_4M.ms.fd"          # Debian 12/13
  "/usr/share/OVMF/OVMF_CODE_4M.ms.fd:/usr/share/OVMF/OVMF_VARS_4M.ms.fd"               # Debian
  "/usr/share/edk2/ovmf/OVMF_CODE.secboot.fd:/usr/share/edk2/ovmf/OVMF_VARS.secboot.fd" # Fedora
  "/usr/share/OVMF/OVMF_CODE.secboot.fd:/usr/share/OVMF/OVMF_VARS.ms.fd"                # older Debian/Ubuntu
)
ovmf_sb_pair() {
  local p
  for p in "${OVMF_SB_PAIRS[@]}"; do
    if [[ -r ${p%%:*} && -r ${p#*:} ]]; then printf '%s\n' "$p"; return 0; fi
  done
  return 1
}

# --------------------------------------------------------------------------
# virt-install profile. Inputs (globals): VM VCPUS RAM_MB DISK_GB WIN_ISO
# VIRTIO_ISO UNATTEND_ISO (may be empty) NO_TPM SB_EXPLICIT (0/1).
# Output: VI_ARGS array.
# --------------------------------------------------------------------------
edition_virt_install_args() {
  VI_ARGS=(
    --connect "$LIBVIRT_URI"
    --name "$VM"
    --metadata "description=onedrive-linux edition=$ED_ID"
    --os-variant "$ED_OSVARIANT"
    --machine q35
    --vcpus "$VCPUS" --cpu host-passthrough
    --memory "$RAM_MB"
    --disk "size=$DISK_GB,bus=virtio,format=qcow2,discard=unmap,boot.order=1"
    # Windows media boots second: on the blank disk OVMF falls through to it.
    --disk "path=$WIN_ISO,device=cdrom,bus=sata,readonly=on,boot.order=2"
    --disk "path=$VIRTIO_ISO,device=cdrom,bus=sata,readonly=on"
  )
  if [[ -n $UNATTEND_ISO ]]; then
    VI_ARGS+=(--disk "path=$UNATTEND_ISO,device=cdrom,bus=sata,readonly=on")
  fi
  VI_ARGS+=(
    --network "network=default,model=virtio"
    --graphics spice --video qxl
    --channel "unix,target.type=virtio,target.name=org.qemu.guest_agent.0"
    --import            # final XML from the start: guest reboots are normal reboots
    --noautoconsole
  )

  case $ED_FAMILY in
    win10)
      VI_ARGS+=(--boot uefi) ;;
    win11)
      if ((SB_EXPLICIT)); then
        local pair
        pair=$(ovmf_sb_pair) || return 1
        VI_ARGS+=(--boot "loader=${pair%%:*},loader.readonly=yes,loader.type=pflash,loader.secure=yes,nvram.template=${pair#*:}"
                  --features smm.state=on)
      else
        VI_ARGS+=(--boot "uefi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes,firmware.feature1.name=enrolled-keys,firmware.feature1.enabled=yes")
      fi
      if ((!NO_TPM)); then
        VI_ARGS+=(--tpm "backend.type=emulator,backend.version=2.0,model=tpm-crb")
      fi ;;
  esac
}
