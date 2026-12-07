<#
.SYNOPSIS
  onedrive-linux post-install, run at first logon (FirstLogonCommands).

.DESCRIPTION
  Idempotent: every step leaves a marker in C:\onedrive-linux\state and is
  skipped next time. Until all steps succeed the script re-runs at each logon
  (scheduled task "onedrive-linux-postinstall"). On success it writes
  C:\onedrive-linux\READY, which the host polls through the guest agent,
  and reboots once.

  Steps:
   1 guest-tools      virtio-win-guest-tools.exe from the virtio CD (drivers,
                      QEMU guest agent, SPICE agent), then wait for network
   2 power            never sleep/hibernate, power button = shut down,
                      no fast startup, Storage Sense off, network = Private
   3 webview2         Evergreen WebView2 runtime if missing (OneDrive sign-in UI)
   4 onedrive-policy  fix-onedrive.ps1: remove DisableFileSyncNGSC & co.
   5 onedrive         official OneDriveSetup.exe (Microsoft-signed only), /allusers
   6 onedrive-fod     policy FilesOnDemandEnabled=0 (full local copy),
                      KFMBlockOptIn=1 (keep Desktop/Documents out of OneDrive)
   7 syncthing        Syncthing Windows Setup (per user, starts at logon),
                      GUI on 127.0.0.1 only
   8 repair-tasks     scheduled tasks OneDrive-Repair (logon, user, -Launch)
                      and OneDrive-Repair-System (startup, SYSTEM)
   9 ready            remove cached unattend files, write READY, reboot
#>
[CmdletBinding()]
param([switch]$Force)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'odl-common.ps1')

# Started from the CD (manual flow)? Copy everything to C:\onedrive-linux and
# continue from there, so the scheduled tasks never point at a removable drive.
if ($PSScriptRoot -ne $script:OdlDir) {
    New-Item -ItemType Directory -Path $script:OdlDir -Force | Out-Null
    Copy-Item -Path (Join-Path $PSScriptRoot '*') -Destination $script:OdlDir -Recurse -Force
    $fwd = @()
    if ($Force) { $fwd += '-Force' }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:OdlDir 'postinstall.ps1') @fwd
    exit $LASTEXITCODE
}
$script:OdlLog = Join-Path $script:OdlDir 'postinstall.log'
$stateDir = Join-Path $script:OdlDir 'state'
New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
try { Start-Transcript -Path (Join-Path $script:OdlDir 'postinstall.transcript.log') -Append | Out-Null } catch { Write-Verbose 'transcript unavailable' }

$script:Failed = @()
$taskName = 'onedrive-linux-postinstall'

function Invoke-OdlStep {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Body)
    $marker = Join-Path $stateDir "$Name.done"
    if ((Test-Path $marker) -and -not $Force) { Write-OdlLog "step ${Name}: already done"; return }
    Write-OdlLog "step ${Name}: start"
    try {
        & $Body
        Set-Content -Path $marker -Value (Get-Date -Format s)
        Write-OdlLog "step ${Name}: OK"
    } catch {
        $script:Failed += $Name
        Write-OdlLog "step ${Name}: FAILED: $($_.Exception.Message)" 'ERROR'
    }
}

function Find-OdlCdFile([string]$Relative) {
    foreach ($d in Get-PSDrive -PSProvider FileSystem) {
        $p = Join-Path $d.Root $Relative
        if (Test-Path $p) { return $p }
    }
    return $null
}

Write-OdlLog "postinstall start as $env:USERNAME (admin=$(Test-OdlAdmin))"
if (-not (Test-OdlAdmin)) { Write-OdlLog 'not elevated: most steps will fail' 'ERROR' }

# Re-run at every logon until READY (a reboot by the guest tools must not stop us).
if (-not (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue)) {
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
    Write-OdlLog "registered $taskName (runs at logon until READY)"
}

# ---- 1. guest tools -------------------------------------------------------------------
Invoke-OdlStep 'guest-tools' {
    $tools = Find-OdlCdFile 'virtio-win-guest-tools.exe'
    if (-not $tools) { throw 'virtio-win-guest-tools.exe not found on any drive (is the virtio CD attached?)' }
    # Trust the driver publisher first so the silent install never shows
    # "Would you like to install this device software?".
    $cat = Find-OdlCdFile 'NetKVM\w10\amd64\netkvm.cat'
    if (-not $cat) { $cat = Find-OdlCdFile 'NetKVM\w11\amd64\netkvm.cat' }
    if ($cat) {
        $cert = (Get-AuthenticodeSignature -FilePath $cat).SignerCertificate
        if ($cert) {
            $tmp = Join-Path $env:TEMP 'virtio-publisher.cer'
            [IO.File]::WriteAllBytes($tmp, $cert.Export('Cert'))
            Import-Certificate -FilePath $tmp -CertStoreLocation Cert:\LocalMachine\TrustedPublisher | Out-Null
            Write-OdlLog "trusted driver publisher: $($cert.Subject)"
        }
    }
    $p = Start-Process -FilePath $tools -ArgumentList '/install', '/quiet', '/norestart' -Wait -PassThru
    Write-OdlLog "guest tools exit code $($p.ExitCode)"
    if ($p.ExitCode -notin 0, 3010) { throw "guest tools installer failed ($($p.ExitCode))" }
}
if (-not (Wait-OdlNetwork -TimeoutSec 600)) { Write-OdlLog 'no internet access after 10 min' 'ERROR' }

# ---- 2. power & system settings ----------------------------------------------------------
Invoke-OdlStep 'power' {
    & powercfg.exe /change standby-timeout-ac 0
    & powercfg.exe /change hibernate-timeout-ac 0
    & powercfg.exe /change monitor-timeout-ac 0
    & powercfg.exe /hibernate off
    # power button (PBUTTONACTION) = 3 = shut down, so the host's ACPI shutdown works
    & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_BUTTONS PBUTTONACTION 3
    & powercfg.exe /setactive SCHEME_CURRENT
    New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name HiberbootEnabled -PropertyType DWord -Value 0 -Force | Out-Null
    # Storage Sense could turn pinned files back into cloud-only placeholders
    New-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\StorageSense' -Force | Out-Null
    New-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\StorageSense' -Name AllowStorageSenseGlobal -PropertyType DWord -Value 0 -Force | Out-Null
    # the libvirt NAT network is trusted: Private profile
    Get-NetConnectionProfile -ErrorAction SilentlyContinue | Set-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue
}

# ---- 3. WebView2 ---------------------------------------------------------------------------------
Invoke-OdlStep 'webview2' {
    $pv = (Get-ItemProperty -Path "HKLM:\$($script:WebView2ClientKey)" -Name pv -ErrorAction SilentlyContinue).pv
    if ($pv -and $pv -ne '0.0.0.0') { Write-OdlLog "WebView2 runtime present ($pv)"; return }
    $setup = Join-Path $env:TEMP 'MicrosoftEdgeWebview2Setup.exe'
    Get-OdlFile -Url $script:WebView2SetupUrl -OutFile $setup
    if (-not (Test-MicrosoftSignature -Path $setup)) { throw 'WebView2 bootstrapper is not Microsoft-signed' }
    $p = Start-Process -FilePath $setup -ArgumentList '/silent', '/install' -Wait -PassThru
    Write-OdlLog "WebView2 setup exit code $($p.ExitCode)"
}

# ---- 4. OneDrive policy fix (before installing) --------------------------------------------
Invoke-OdlStep 'onedrive-policy' {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'fix-onedrive.ps1') | ForEach-Object { Write-OdlLog "fix-onedrive: $_" }
    # exit code 1 is expected here (OneDrive not installed/running yet)
}

# ---- 5. OneDrive per-machine -----------------------------------------------------------------
Invoke-OdlStep 'onedrive' {
    $machineExe = Join-Path $env:ProgramFiles 'Microsoft OneDrive\OneDrive.exe'
    if (Test-Path $machineExe) { Write-OdlLog "OneDrive already installed per-machine"; return }
    Install-OdlOneDrive
}

# ---- 6. OneDrive policy: full local copy ------------------------------------------------------
Invoke-OdlStep 'onedrive-fod' {
    $k = 'HKLM:\SOFTWARE\Policies\Microsoft\OneDrive'
    New-Item -Path $k -Force | Out-Null
    New-ItemProperty -Path $k -Name FilesOnDemandEnabled -PropertyType DWord -Value 0 -Force | Out-Null
    New-ItemProperty -Path $k -Name KFMBlockOptIn -PropertyType DWord -Value 1 -Force | Out-Null
}

# ---- 7. Syncthing (per user, starts at logon) ------------------------------------------------------
# SyncTrayzor is archived; "Syncthing Windows Setup" by Bill Stewart is the
# installer the Syncthing docs list for Windows. /currentuser = no service,
# starts at logon of this user (same session as OneDrive). Its GUI listens on
# 127.0.0.1:8384 by default; onedrive-pair enforces that again.
Invoke-OdlStep 'syncthing' {
    $exe = Join-Path $env:LOCALAPPDATA 'Programs\Syncthing\syncthing.exe'
    if (Test-Path $exe) { Write-OdlLog "Syncthing already installed: $exe"; return }
    $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/Bill-Stewart/SyncthingWindowsSetup/releases/latest' `
        -Headers @{ 'User-Agent' = 'onedrive-linux' } -UseBasicParsing
    $asset = $rel.assets | Where-Object { $_.name -match '^syncthing.*setup.*\.exe$' } | Select-Object -First 1
    if (-not $asset) { throw "no setup .exe in release $($rel.tag_name)" }
    $setup = Join-Path $env:TEMP $asset.name
    Get-OdlFile -Url $asset.browser_download_url -OutFile $setup
    $sig = Get-AuthenticodeSignature -FilePath $setup
    $hash = (Get-FileHash -Algorithm SHA256 -Path $setup).Hash
    Write-OdlLog "Syncthing setup $($rel.tag_name): signature $($sig.Status), SHA256 $hash"
    if ($sig.Status -eq 'HashMismatch' -or $sig.Status -eq 'NotTrusted') { throw "bad signature on $($asset.name): $($sig.Status)" }
    $p = Start-Process -FilePath $setup -ArgumentList '/currentuser', '/silent' -Wait -PassThru
    Write-OdlLog "Syncthing setup exit code $($p.ExitCode)"
    if ($p.ExitCode -ne 0) { throw "Syncthing setup failed ($($p.ExitCode))" }
}

# ---- 8. OneDrive repair tasks ---------------------------------------------------------------------
Invoke-OdlStep 'repair-tasks' {
    $fix = Join-Path $script:OdlDir 'fix-onedrive.ps1'
    # user context, not elevated: OneDrive refuses to run with admin rights
    $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$fix`" -Launch"
    $t = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $t.Delay = 'PT30S'
    $pr = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName 'OneDrive-Repair' -Action $a -Trigger $t -Principal $pr -Force | Out-Null
    # SYSTEM at startup: clears machine-wide policies a debloat tool may re-apply
    $a2 = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$fix`""
    $t2 = New-ScheduledTaskTrigger -AtStartup
    $pr2 = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName 'OneDrive-Repair-System' -Action $a2 -Trigger $t2 -Principal $pr2 -Force | Out-Null
}

# ---- 9. done ------------------------------------------------------------------------------------------
if ($script:Failed.Count -gt 0) {
    Set-Content -Path (Join-Path $script:OdlDir 'FAILED') -Value ($script:Failed -join ',')
    Write-OdlLog "postinstall incomplete, failed steps: $($script:Failed -join ', '). Retrying at next logon." 'ERROR'
    try { Stop-Transcript | Out-Null } catch { Write-Verbose 'no transcript' }
    exit 1
}
Remove-Item (Join-Path $script:OdlDir 'FAILED') -ErrorAction SilentlyContinue
# Windows keeps copies of the answer file; drop them (they held the password).
Remove-Item 'C:\Windows\Panther\unattend.xml', 'C:\Windows\Panther\unattend-original.xml', 'C:\Windows\System32\Sysprep\unattend.xml' -Force -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
Set-Content -Path (Join-Path $script:OdlDir 'READY') -Value (Get-Date -Format s)
Write-OdlLog 'READY. Rebooting in 20 s.'
try { Stop-Transcript | Out-Null } catch { Write-Verbose 'no transcript' }
& shutdown.exe /r /t 20 /c 'onedrive-linux setup finished'
exit 0
