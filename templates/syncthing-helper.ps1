<#
.SYNOPSIS
  Guest side of onedrive-pair: read / configure the VM's Syncthing.

.DESCRIPTION
  Runs as SYSTEM through the QEMU guest agent. Talks to the Syncthing instance
  of the auto-logon user via its REST API on 127.0.0.1, using the API key
  from that user's config.xml. Prints one JSON object.

  -Action info       deviceId, user, OneDrive folder, signed-in?, Syncthing up?
  -Action configure  add the host device, share the OneDrive folder with it
                     (same folder ID, Send & Receive), GUI on 127.0.0.1 only,
                     write the ignore patterns (.stignore)
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('info', 'configure')][string]$Action,
    [string]$HostId,
    [string]$HostName = 'linux-host',
    [string]$HostAddress,
    [string]$FolderId = 'onedrive',
    [string]$FolderLabel = 'OneDrive',
    [string]$IgnoreB64
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'odl-common.ps1')
$script:OdlQuiet = $true
$script:OdlLog = Join-Path $script:OdlDir 'syncthing-helper.log'

$out = [ordered]@{ ok = $false; action = $Action; user = $null; deviceId = $null; syncthingRunning = $false
    guiAddress = $null; oneDriveFolder = $null; oneDriveSignedIn = $false; error = $null }

function Send-OdlResult { [pscustomobject]$out | ConvertTo-Json -Depth 4 -Compress | Write-Output }

try {
    $user = Get-OdlAutoLogonUser
    if (-not $user) { throw 'no auto-logon user configured' }
    $out.user = $user
    $sid = Get-OdlUserSid -User $user
    $userProfile = if ($sid) { Get-OdlUserProfile -Sid $sid } else { $null }
    if (-not $userProfile) { $userProfile = "C:\Users\$user" }

    # --- OneDrive folder of that user (business account first) ---
    if ($sid) {
        $acc = Get-ChildItem -Path "Registry::HKEY_USERS\$sid\Software\Microsoft\OneDrive\Accounts" -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -like 'Business*' } | Select-Object -First 1
        if ($acc) {
            $uf = (Get-ItemProperty -Path $acc.PSPath -Name UserFolder -ErrorAction SilentlyContinue).UserFolder
            if ($uf -and (Test-Path $uf)) { $out.oneDriveFolder = $uf; $out.oneDriveSignedIn = $true }
        }
    }
    if (-not $out.oneDriveFolder) {
        $d = Get-ChildItem -Path $userProfile -Directory -Filter 'OneDrive - *' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($d) { $out.oneDriveFolder = $d.FullName; $out.oneDriveSignedIn = $true }
    }

    # --- Syncthing config + API ---
    $cfgPath = Join-Path $userProfile 'AppData\Local\Syncthing\config.xml'
    if (-not (Test-Path $cfgPath)) { throw "Syncthing config not found ($cfgPath): has Syncthing run once in the user session?" }
    [xml]$cfg = Get-Content -Path $cfgPath -Raw
    $apiKey = $cfg.configuration.gui.apikey
    $out.guiAddress = $cfg.configuration.gui.address
    $hostPort = ($out.guiAddress -split ':')[-1]
    $base = "http://127.0.0.1:$hostPort"
    $hdr = @{ 'X-API-Key' = $apiKey }
    function Invoke-St([string]$Method, [string]$Path, $Body) {
        $p = @{ Method = $Method; Uri = "$base$Path"; Headers = $hdr; UseBasicParsing = $true; TimeoutSec = 30 }
        if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 6 -Compress); $p.ContentType = 'application/json' }
        return Invoke-RestMethod @p
    }
    $status = Invoke-St 'GET' '/rest/system/status' $null
    $out.syncthingRunning = $true
    $out.deviceId = $status.myID

    if ($Action -eq 'configure') {
        if (-not $HostId) { throw '-HostId is required' }
        if (-not $out.oneDriveFolder) { throw 'OneDrive folder not found: sign in to OneDrive in the VM first (odvm)' }
        $addresses = @('dynamic')
        if ($HostAddress) { $addresses = @($HostAddress, 'dynamic') }

        Invoke-St 'PUT' "/rest/config/devices/$HostId" @{ deviceID = $HostId; name = $HostName; addresses = $addresses } | Out-Null

        $existing = $null
        try { $existing = Invoke-St 'GET' "/rest/config/folders/$FolderId" $null } catch { $existing = $null }
        if ($existing) {
            $devs = @($existing.devices | ForEach-Object { $_.deviceID })
            if ($devs -notcontains $HostId) {
                $newDevs = @($existing.devices) + @(@{ deviceID = $HostId })
                Invoke-St 'PATCH' "/rest/config/folders/$FolderId" @{ devices = $newDevs } | Out-Null
            }
        } else {
            Invoke-St 'PUT' "/rest/config/folders/$FolderId" @{
                id = $FolderId; label = $FolderLabel; path = $out.oneDriveFolder; type = 'sendreceive'
                fsWatcherEnabled = $true
                devices = @(@{ deviceID = $out.deviceId }, @{ deviceID = $HostId })
            } | Out-Null
        }
        # GUI / REST API reachable from inside the VM only
        Invoke-St 'PATCH' '/rest/config/gui' @{ address = "127.0.0.1:$hostPort" } | Out-Null
        if ($IgnoreB64) {
            $lines = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($IgnoreB64)) -split "`r?`n"
            Invoke-St 'POST' "/rest/db/ignores?folder=$FolderId" @{ ignore = @($lines) } | Out-Null
        }
        Write-OdlLog "configured: host $HostId, folder $FolderId -> $($out.oneDriveFolder)"
    }
    $out.ok = $true
} catch {
    $out.error = $_.Exception.Message
    Write-OdlLog "helper $Action failed: $($out.error)" 'ERROR'
}
Send-OdlResult
if ($out.ok) { exit 0 } else { exit 1 }
