<#
.SYNOPSIS
    Checks whether a Windows PC is properly joined to Entra ID and enrolled in Intune (MDM).
.DESCRIPTION
    Read-only health check for support tickets. Reports:
      - Join state (Entra ID joined, hybrid joined, domain joined, workplace/registered)
      - Tenant and device ID
      - Primary Refresh Token (PRT) status for the signed-in user
      - MDM enrollment (Intune) found in the registry, with the enrolled UPN
      - Last MDM sync time (from the enrollment client's scheduled tasks)
      - Intune MDM device certificate and its expiry date
      - Intune Management Extension and push-routing services
      - MDM errors in the event log over the last 7 days
    Each check is marked PASS, WARN or FAIL, with an overall result at the end.
    Does not need admin rights and changes nothing. Works in Windows PowerShell 5.1 and PowerShell 7+.
.PARAMETER OutFile
    Optional path to also save the report as a text file.
.PARAMETER Days
    How many days of MDM event log errors to look at. Default 7.
.EXAMPLE
    .\Get-EnrollmentHealth.ps1
.EXAMPLE
    .\Get-EnrollmentHealth.ps1 -OutFile "$env:USERPROFILE\Desktop\enrollment-health.txt"
#>
[CmdletBinding()]
param(
    [string]$OutFile,
    [int]$Days = 7
)

$ErrorActionPreference = 'Continue'
$results = New-Object System.Collections.Generic.List[object]
$info    = New-Object System.Collections.Generic.List[string]

function Add-Result([string]$Check, [ValidateSet('PASS','WARN','FAIL','INFO')][string]$Status, [string]$Detail) {
    $results.Add([pscustomobject]@{ Check = $Check; Status = $Status; Detail = $Detail })
}

# --- 1. Join state (dsregcmd) ---------------------------------------------
$dsreg = @{}
try {
    $raw = & dsregcmd.exe /status 2>$null
    foreach ($line in $raw) {
        if ($line -match '^\s*([A-Za-z0-9 ]+?)\s*:\s*(.*)$') { $dsreg[$Matches[1].Trim()] = $Matches[2].Trim() }
    }
} catch { }

if ($dsreg.Count -eq 0) {
    Add-Result 'Join state' 'FAIL' 'Could not run dsregcmd /status'
} else {
    $aad    = $dsreg['AzureAdJoined']    -eq 'YES'
    $domain = $dsreg['DomainJoined']     -eq 'YES'
    $wpj    = $dsreg['WorkplaceJoined']  -eq 'YES'
    $joinText = if ($aad -and $domain) { 'Hybrid Entra ID joined' }
                elseif ($aad)          { 'Entra ID joined' }
                elseif ($domain)       { 'Domain joined only (not in Entra ID)' }
                elseif ($wpj)          { 'Entra ID registered (personal/BYOD device)' }
                else                   { 'Not joined to Entra ID or a domain' }
    $joinStatus = if ($aad) { 'PASS' } elseif ($wpj -or $domain) { 'WARN' } else { 'FAIL' }
    Add-Result 'Join state' $joinStatus $joinText

    if ($dsreg['TenantName']) { $info.Add("Tenant        : $($dsreg['TenantName'])") }
    if ($dsreg['DeviceId'])   { $info.Add("Device ID     : $($dsreg['DeviceId'])") }

    if ($aad) {
        $prt = $dsreg['AzureAdPrt']
        if ($prt -eq 'YES')    { Add-Result 'User sign-in token (PRT)' 'PASS' 'Signed-in user has a valid Primary Refresh Token' }
        elseif ($prt -eq 'NO') { Add-Result 'User sign-in token (PRT)' 'FAIL' 'No PRT: SSO to Microsoft 365 and Intune check-in may fail. Sign out and back in, or check the device in Entra ID.' }
        else                   { Add-Result 'User sign-in token (PRT)' 'WARN' 'PRT state unknown (run as the signed-in user)' }
    }
}

# --- 2. MDM enrollment in the registry ------------------------------------
$enrollment = $null
try {
    $enrollment = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Enrollments' -ErrorAction Stop |
        ForEach-Object { Get-ItemProperty $_.PSPath } |
        Where-Object { $_.ProviderID -eq 'MS DM Server' } |
        Select-Object -First 1
} catch { }

if ($enrollment) {
    $state = $enrollment.EnrollmentState
    $upn   = $enrollment.UPN
    $detail = "Enrolled in Intune" + $(if ($upn) { " as $upn" } else { '' })
    if ($state -and $state -ne 1) {
        Add-Result 'Intune enrollment' 'WARN' "$detail, but enrollment state is $state (1 = enrolled)"
    } else {
        Add-Result 'Intune enrollment' 'PASS' $detail
    }
    $enrollId = $enrollment.PSChildName
    $info.Add("Enrollment ID : $enrollId")
} else {
    Add-Result 'Intune enrollment' 'FAIL' 'No Intune (MS DM Server) enrollment found on this device'
    $enrollId = $null
}

# --- 3. Last MDM sync -----------------------------------------------------
if ($enrollId) {
    $lastSync = $null
    try {
        $tasks = Get-ScheduledTask -TaskPath "\Microsoft\Windows\EnterpriseMgmt\$enrollId\" -ErrorAction Stop
        $lastSync = $tasks | ForEach-Object { (Get-ScheduledTaskInfo -InputObject $_ -ErrorAction SilentlyContinue).LastRunTime } |
            Where-Object { $_ -and $_.Year -gt 2000 } | Sort-Object -Descending | Select-Object -First 1
    } catch { }
    if ($lastSync) {
        $age = (Get-Date) - $lastSync
        $ageText = "{0:yyyy-MM-dd HH:mm} ({1:N0} hours ago)" -f $lastSync, $age.TotalHours
        if ($age.TotalHours -le 24)    { Add-Result 'Last MDM sync' 'PASS' $ageText }
        elseif ($age.TotalDays -le 7)  { Add-Result 'Last MDM sync' 'WARN' "$ageText. Sync from Settings > Accounts > Access work or school > Info > Sync" }
        else                           { Add-Result 'Last MDM sync' 'FAIL' "$ageText. Device has not checked in for over a week" }
    } else {
        Add-Result 'Last MDM sync' 'WARN' 'Could not read the sync schedule (it may need admin rights)'
    }
}

# --- 4. Intune MDM device certificate -------------------------------------
$cert = Get-ChildItem Cert:\LocalMachine\My -ErrorAction SilentlyContinue |
    Where-Object { $_.Issuer -like '*Microsoft Intune MDM Device CA*' } |
    Sort-Object NotAfter -Descending | Select-Object -First 1
if ($cert) {
    $daysLeft = [int]($cert.NotAfter - (Get-Date)).TotalDays
    $certText = "Expires $($cert.NotAfter.ToString('yyyy-MM-dd')) ($daysLeft days left)"
    if ($daysLeft -lt 0)       { Add-Result 'MDM device certificate' 'FAIL' "Expired. $certText. The device needs to re-enroll." }
    elseif ($daysLeft -lt 30)  { Add-Result 'MDM device certificate' 'WARN' "$certText. It should renew automatically on the next sync." }
    else                       { Add-Result 'MDM device certificate' 'PASS' $certText }
} elseif ($enrollment) {
    Add-Result 'MDM device certificate' 'FAIL' 'Device is enrolled but no Intune MDM certificate was found'
}

# --- 5. Services ----------------------------------------------------------
foreach ($svc in @(
    @{ Name = 'IntuneManagementExtension'; Label = 'Intune Management Extension'; Why = 'needed for Win32 apps and PowerShell scripts from Intune' },
    @{ Name = 'dmwappushservice';          Label = 'Device push routing (dmwappushservice)'; Why = 'needed for Intune push notifications' }
)) {
    $s = Get-Service -Name $svc.Name -ErrorAction SilentlyContinue
    if (-not $s) {
        $st = if ($svc.Name -eq 'IntuneManagementExtension') { 'INFO' } else { 'WARN' }
        Add-Result $svc.Label $st "Not installed ($($svc.Why))"
    } elseif ($s.Status -eq 'Running') {
        Add-Result $svc.Label 'PASS' 'Running'
    } elseif ($s.StartType -eq 'Disabled') {
        Add-Result $svc.Label 'FAIL' "Disabled ($($svc.Why))"
    } else {
        # Both services can sit stopped until they are triggered, so stopped is not an error by itself
        Add-Result $svc.Label 'INFO' "$($s.Status), start type $($s.StartType)"
    }
}

# --- 6. MDM errors in the event log ---------------------------------------
$logName = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'
$errors   = @()
$logError = $null
try {
    $errors = @(Get-WinEvent -FilterHashtable @{ LogName = $logName; Level = 1, 2; StartTime = (Get-Date).AddDays(-$Days) } -ErrorAction Stop)
} catch {
    # Get-WinEvent throws when nothing matches; only that case means "no errors".
    # Anything else (log missing, access denied) must not be reported as a PASS.
    if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { $logError = $_.Exception.Message }
}
if ($logError) {
    Add-Result "MDM errors (last $Days days)" 'WARN' "Could not read the MDM event log: $logError"
} elseif ($errors.Count -eq 0) {
    Add-Result "MDM errors (last $Days days)" 'PASS' 'None'
} else {
    $top = $errors | Group-Object Id | Sort-Object Count -Descending | Select-Object -First 3 |
        ForEach-Object { "event $($_.Name) x$($_.Count)" }
    $status = if ($errors.Count -ge 20) { 'FAIL' } else { 'WARN' }
    Add-Result "MDM errors (last $Days days)" $status ("{0} errors: {1}. See Event Viewer > {2}" -f $errors.Count, ($top -join ', '), $logName)
}

# --- Report ---------------------------------------------------------------
$overall = if ($results.Status -contains 'FAIL') { 'UNHEALTHY' }
           elseif ($results.Status -contains 'WARN') { 'NEEDS ATTENTION' }
           else { 'HEALTHY' }

$lines = @()
$lines += "===== Enrollment Health - $env:COMPUTERNAME - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ====="
$info | ForEach-Object { $lines += $_ }
$lines += ''
foreach ($r in $results) {
    $lines += "[{0}] {1}" -f $r.Status.PadRight(4), $r.Check
    $lines += "       $($r.Detail)"
}
$lines += ''
$lines += "Overall: $overall"
$lines += '=' * 60

$report = $lines -join [Environment]::NewLine
Write-Output $report

if ($OutFile) {
    $report | Out-File -FilePath $OutFile -Encoding utf8
    Write-Output "Report saved to $OutFile"
}
