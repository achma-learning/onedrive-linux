<#
.SYNOPSIS
  Diagnose and repair "OneDrive is installed but will not launch".

.DESCRIPTION
  Cause: the machine (or a debloat tool) set the policy
  "Prevent the usage of OneDrive for file storage", i.e. DisableFileSyncNGSC=1
  (or the legacy DisableFileSync=1). OneDrive.exe then exits immediately.

  1. Diagnose: find OneDrive.exe (per-user or per-machine install), read the
     policy keys under HKLM, HKCU, and every loaded HKU\<SID> when run as SYSTEM.
  2. Fix: remove DisableFileSyncNGSC / DisableFileSync when they are 1
     (HKLM needs admin), then gpupdate /force.
  3. Launch (-Launch, user context only): start OneDrive if it is not running.
  4. Verify: is a OneDrive process running?
  5. If it still fails: dump the last 20 OneDrive-related Application events
     to the log and suggest a reinstall (-Reinstall does it).

  Run as SYSTEM by the host (onedrive-fix) and at every logon by the
  "OneDrive-Repair" scheduled tasks.

.PARAMETER Launch    Start OneDrive in the current user session if needed.
.PARAMETER Json      Print one machine-readable JSON object (for the host).
.PARAMETER Reinstall Download (Microsoft-signed only) and reinstall OneDrive.
#>
[CmdletBinding()]
param([switch]$Launch, [switch]$Json, [switch]$Reinstall)

. (Join-Path $PSScriptRoot 'odl-common.ps1')
$script:OdlQuiet = [bool]$Json
$script:OdlLog = Join-Path $script:OdlDir 'fix-onedrive.log'

$isSystem = Test-OdlSystem
$isAdmin = Test-OdlAdmin
$result = [ordered]@{
    ok              = $false
    context         = $(if ($isSystem) { 'SYSTEM' } elseif ($isAdmin) { 'admin' } else { 'user' })
    computer        = $env:COMPUTERNAME
    installed       = $false
    exe             = $null
    policiesFound   = @()
    policiesRemoved = @()
    policiesLeft    = @()
    userPolicy      = @{}
    running         = $false
    launched        = $false
    reinstalled     = $false
    suggestion      = $null
    errors          = @()
    events          = @()
}
function Add-OdlError([string]$m) { $result.errors += $m; Write-OdlLog $m 'ERROR' }

Write-OdlLog "fix-onedrive start (context=$($result.context), launch=$Launch, reinstall=$Reinstall)"

# ---- policy keys to inspect -------------------------------------------------
$policyKeys = @(
    'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive',
    'HKLM:\SOFTWARE\WOW6432Node\Policies\Microsoft\Windows\OneDrive'
)
$userKeys = @()
if ($isSystem) {
    Get-ChildItem -Path 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -match '^S-1-5-21-[\d-]+$' } |
        ForEach-Object {
            $userKeys += "Registry::HKEY_USERS\$($_.PSChildName)\SOFTWARE\Policies\Microsoft\OneDrive"
            $userKeys += "Registry::HKEY_USERS\$($_.PSChildName)\SOFTWARE\Policies\Microsoft\Windows\OneDrive"
        }
} else {
    $userKeys = @('HKCU:\SOFTWARE\Policies\Microsoft\OneDrive', 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\OneDrive')
}
$policyKeys += $userKeys

# Report the user OneDrive policy values (read-only information).
foreach ($k in $userKeys | Where-Object { $_ -like '*Microsoft\OneDrive' }) {
    $props = Get-ItemProperty -Path $k -ErrorAction SilentlyContinue
    if ($props) {
        foreach ($p in $props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' }) {
            $result.userPolicy["$k\$($p.Name)"] = $p.Value
        }
    }
}

# ---- reinstall on request ------------------------------------------------------
if ($Reinstall) {
    if (-not $isAdmin) { Add-OdlError 'reinstall needs administrator rights' }
    else {
        try { Install-OdlOneDrive; $result.reinstalled = $true }
        catch { Add-OdlError "reinstall failed: $($_.Exception.Message)" }
    }
}

# ---- 1. diagnose: executable ---------------------------------------------------------
$exe = Get-OdlOneDriveExe
$result.exe = $exe
$result.installed = [bool]$exe
if ($exe) { Write-OdlLog "OneDrive.exe: $exe" } else { Write-OdlLog 'OneDrive.exe not found' 'WARN' }

# ---- 2. diagnose + fix: blocking policies --------------------------------------------------
$removedAny = $false
foreach ($k in $policyKeys) {
    foreach ($name in 'DisableFileSyncNGSC', 'DisableFileSync') {
        $v = Get-ItemProperty -Path $k -Name $name -ErrorAction SilentlyContinue
        if ($null -eq $v) { continue }
        $val = $v.$name
        $id = "$k\$name=$val"
        $result.policiesFound += $id
        if ($val -ne 1) { continue }
        if ($k -like 'HKLM:*' -and -not $isAdmin) {
            $result.policiesLeft += $id
            Add-OdlError "$id needs administrator rights to remove (run onedrive-fix from the host)"
            continue
        }
        try {
            Remove-ItemProperty -Path $k -Name $name -ErrorAction Stop
            $result.policiesRemoved += $id
            $removedAny = $true
            Write-OdlLog "removed blocking policy $id"
        } catch {
            $result.policiesLeft += $id
            Add-OdlError "could not remove ${id}: $($_.Exception.Message)"
        }
    }
}
if ($removedAny) {
    Write-OdlLog 'gpupdate /force'
    Start-Process -FilePath gpupdate.exe -ArgumentList '/force' -Wait -WindowStyle Hidden
}

# ---- 3. launch (user session only: OneDrive refuses to run as SYSTEM / elevated) ------------
if ($Launch -and $exe -and -not $isSystem) {
    if (-not (Get-Process -Name OneDrive -ErrorAction SilentlyContinue)) {
        Write-OdlLog 'OneDrive not running: starting it'
        try {
            Start-Process -FilePath $exe -ArgumentList '/background'
            $result.launched = $true
            Start-Sleep -Seconds 10
        } catch { Add-OdlError "launch failed: $($_.Exception.Message)" }
    }
}

# ---- 4. verify ----------------------------------------------------------------------------------
$result.running = [bool](Get-Process -Name OneDrive -ErrorAction SilentlyContinue)
$result.ok = $result.installed -and ($result.policiesLeft.Count -eq 0) -and $result.running

# ---- 5. still failing: evidence + suggestion -----------------------------------------------------
if (-not $result.ok) {
    if (-not $result.installed) { $result.suggestion = 'reinstall' }
    elseif ($result.policiesLeft.Count -gt 0) { $result.suggestion = 'run-as-admin' }
    elseif ($isSystem) { $result.suggestion = 'reboot-or-logon' }   # can't start it in the user's session from SYSTEM
    else { $result.suggestion = 'reinstall' }
    try {
        $result.events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddDays(-7) } -MaxEvents 3000 -ErrorAction Stop |
            Where-Object { $_.ProviderName -match 'OneDrive' -or $_.Message -match 'OneDrive' } |
            Select-Object -First 20 |
            ForEach-Object {
                [ordered]@{
                    time     = $_.TimeCreated.ToString('s')
                    id       = $_.Id
                    level    = $_.LevelDisplayName
                    provider = $_.ProviderName
                    message  = ($_.Message -replace '\s+', ' ').Substring(0, [Math]::Min(300, ($_.Message -replace '\s+', ' ').Length))
                }
            })
        foreach ($e in $result.events) { Write-OdlLog ("event {0} {1} {2}: {3}" -f $e.time, $e.provider, $e.id, $e.message) 'WARN' }
    } catch {
        Write-OdlLog "no OneDrive events found ($($_.Exception.Message))"
    }
}

Write-OdlLog ("result: ok={0} installed={1} running={2} removed={3} left={4}" -f $result.ok, $result.installed,
    $result.running, $result.policiesRemoved.Count, $result.policiesLeft.Count)

if ($Json) {
    [pscustomobject]$result | ConvertTo-Json -Depth 4 -Compress | Write-Output
} else {
    Write-Output ("OneDrive installed : {0} {1}" -f $result.installed, $result.exe)
    Write-Output ("Blocking policies  : found {0}, removed {1}, left {2}" -f $result.policiesFound.Count,
        $result.policiesRemoved.Count, $result.policiesLeft.Count)
    Write-Output ("OneDrive running   : {0}" -f $result.running)
    if ($result.ok) { Write-Output 'OK' } else { Write-Output "FAIL (suggestion: $($result.suggestion))" }
}
if ($result.ok) { exit 0 } else { exit 1 }
