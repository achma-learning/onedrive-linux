# odl-common.ps1: helpers shared by the onedrive-linux guest scripts.
# Dot-sourced by postinstall.ps1, fix-onedrive.ps1 and syncthing-helper.ps1.
# Targets Windows PowerShell 5.1 (built into Windows 10/11).

Set-StrictMode -Version 2.0

$script:OdlDir = 'C:\onedrive-linux'
$script:OdlLog = Join-Path $script:OdlDir 'onedrive-linux.log'
$script:OdlQuiet = $false

# Official Microsoft download links (resolved and checked 2026-12-07):
#   OneDriveSetup.exe (amd64, standard ring) and the WebView2 Evergreen bootstrapper.
$script:OneDriveSetupUrl = 'https://go.microsoft.com/fwlink/?linkid=844652'
$script:WebView2SetupUrl = 'https://go.microsoft.com/fwlink/p/?LinkId=2124703'
$script:WebView2ClientKey = 'SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'

# TLS 1.2 for Invoke-WebRequest on Windows PowerShell 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'   # makes Invoke-WebRequest ~10x faster on 5.1

function Write-OdlLog {
    param([Parameter(Mandatory)][string]$Message, [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    if (-not (Test-Path $script:OdlDir)) { New-Item -ItemType Directory -Path $script:OdlDir -Force | Out-Null }
    Add-Content -Path $script:OdlLog -Value $line -Encoding UTF8
    if (-not $script:OdlQuiet) { Write-Information -MessageData $line -InformationAction Continue }
}

function Test-OdlAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-OdlSystem {
    return ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -eq 'S-1-5-18')
}

function Wait-OdlNetwork {
    param([int]$TimeoutSec = 600)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            Invoke-WebRequest -Uri 'https://go.microsoft.com/fwlink/?linkid=844652' -Method Head -UseBasicParsing -TimeoutSec 15 -MaximumRedirection 0 -ErrorAction Stop | Out-Null
            return $true
        } catch {
            # a 3xx answer also proves connectivity
            if ($_.Exception.Response) { return $true }
        }
        Start-Sleep -Seconds 10
    }
    return $false
}

function Get-OdlFile {
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$OutFile, [hashtable]$Headers = @{})
    for ($i = 1; $i -le 3; $i++) {
        try {
            Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing -Headers $Headers -TimeoutSec 600 -ErrorAction Stop
            return
        } catch {
            Write-OdlLog "download attempt $i of $Url failed: $($_.Exception.Message)" 'WARN'
            Start-Sleep -Seconds (5 * $i)
        }
    }
    throw "could not download $Url"
}

# True only for a valid Authenticode signature issued to Microsoft Corporation.
function Test-MicrosoftSignature {
    param([Parameter(Mandatory)][string]$Path)
    $sig = Get-AuthenticodeSignature -FilePath $Path
    $ok = ($sig.Status -eq 'Valid') -and ($null -ne $sig.SignerCertificate) -and
          ($sig.SignerCertificate.Subject -match 'O=Microsoft Corporation')
    Write-OdlLog ("signature of {0}: {1} / {2}" -f (Split-Path $Path -Leaf), $sig.Status,
                  $(if ($sig.SignerCertificate) { $sig.SignerCertificate.Subject } else { 'none' }))
    return $ok
}

# OneDrive.exe locations: per-machine first, then per-user for every profile.
function Get-OdlOneDriveExe {
    $candidates = @(
        (Join-Path $env:ProgramFiles 'Microsoft OneDrive\OneDrive.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft OneDrive\OneDrive.exe')
    )
    if (-not (Test-OdlSystem)) {
        $candidates += (Join-Path $env:LOCALAPPDATA 'Microsoft\OneDrive\OneDrive.exe')
    }
    $candidates += Get-ChildItem -Path 'C:\Users\*\AppData\Local\Microsoft\OneDrive\OneDrive.exe' -ErrorAction SilentlyContinue |
        ForEach-Object { $_.FullName }
    foreach ($c in $candidates) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}

# Download the official OneDriveSetup.exe, refuse it unless Microsoft-signed,
# install per-machine. Needs administrator rights.
function Install-OdlOneDrive {
    $setup = Join-Path $env:TEMP 'OneDriveSetup.exe'
    Get-OdlFile -Url $script:OneDriveSetupUrl -OutFile $setup
    if (-not (Test-MicrosoftSignature -Path $setup)) {
        Remove-Item $setup -Force -ErrorAction SilentlyContinue
        throw 'OneDriveSetup.exe is not signed by Microsoft: refusing to run it'
    }
    Write-OdlLog 'installing OneDrive per-machine (/allusers /silent)'
    $p = Start-Process -FilePath $setup -ArgumentList '/allusers', '/silent' -Wait -PassThru
    Write-OdlLog "OneDriveSetup exit code $($p.ExitCode)"
    Remove-Item $setup -Force -ErrorAction SilentlyContinue
    if (-not (Get-OdlOneDriveExe)) { throw 'OneDrive.exe not found after installation' }
}

# The user that logs on automatically (the OneDrive user).
function Get-OdlAutoLogonUser {
    $wl = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
    if ($wl -and $wl.PSObject.Properties['DefaultUserName'] -and $wl.DefaultUserName) { return [string]$wl.DefaultUserName }
    return $null
}

function Get-OdlUserSid {
    param([Parameter(Mandatory)][string]$User)
    try {
        return (New-Object Security.Principal.NTAccount($User)).Translate([Security.Principal.SecurityIdentifier]).Value
    } catch { return $null }
}

function Get-OdlUserProfile {
    param([Parameter(Mandatory)][string]$Sid)
    $p = Get-CimInstance -ClassName Win32_UserProfile -Filter "SID='$Sid'" -ErrorAction SilentlyContinue
    if ($p) { return $p.LocalPath }
    return $null
}
