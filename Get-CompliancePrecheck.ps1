<#
.SYNOPSIS
    Checks a Windows PC against the settings an Intune Windows compliance policy usually looks at.
.DESCRIPTION
    Read-only: changes no settings, and only writes a file if you use -ExportPath.
    Outputs one object per check with Check, Status and Detail, then a VERDICT row.
    Status is Compliant, NonCompliant, Unknown (could not be checked) or Info (not a pass/fail).
    The VERDICT row says LikelyCompliant, LikelyNonCompliant or Unknown, because Intune has the final say.
    BitLocker, Secure Boot and TPM need an elevated session; otherwise they return Unknown.
    This is a precheck: Intune's own result can differ, for example until the next restart.
.PARAMETER MinOSBuild
    Lowest OS build your policy accepts: 26100, 26100.1234 or 10.0.26100.1234. Without it, the OS build is Info only.
.PARAMETER ExportPath
    Optional path to also save the results as CSV. An existing file is overwritten.
.EXAMPLE
    .\Get-CompliancePrecheck.ps1
.EXAMPLE
    .\Get-CompliancePrecheck.ps1 -MinOSBuild 26100 -ExportPath "$env:USERPROFILE\Desktop\precheck.csv"
#>
[CmdletBinding()]
param(
    [ValidatePattern('^(10\.0\.)?\d{5}(\.\d+)?$')][string]$MinOSBuild,
    [string]$ExportPath
)

# Most errors don't stop a script by default and would skip catch; module cmdlets ignore this, so they also get -ErrorAction Stop.
$ErrorActionPreference = 'Stop'

# A list grows in place, while += on an array copies the whole array for every result.
$results = New-Object System.Collections.Generic.List[object]

# One place to build results keeps every object the same shape, so sorting and exporting work reliably.
function Add-Result {
    param(
        [string]$Check,
        [ValidateSet('Compliant', 'NonCompliant', 'LikelyCompliant', 'LikelyNonCompliant', 'Unknown', 'Info')][string]$Status,
        [string]$Detail
    )
    $results.Add([pscustomobject]@{ Check = $Check; Status = $Status; Detail = $Detail })
}

# Elevation is tested up front because Get-Tpm returns blanks without admin, which would look like "no TPM".
$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin   = ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$needAdmin = 'Not checked: run PowerShell as administrator'

# The patch revision is added from the registry because a policy minimum can include it and CIM leaves it out.
try {
    $os  = Get-CimInstance -ClassName Win32_OperatingSystem
    $ubr = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
    $osVersion = [version]"$($os.Version).$ubr"
    if (-not $MinOSBuild) {
        Add-Result 'OS build' 'Info' "$osVersion (no minimum given)"
    } else {
        # The prefix is normalised because comparing 26100 with 10.0.26100 directly would always fail.
        $minimum = [version]('10.0.' + ($MinOSBuild -replace '^10\.0\.'))
        $osStatus = if ($osVersion -ge $minimum) { 'Compliant' } else { 'NonCompliant' }
        Add-Result 'OS build' $osStatus "$osVersion (minimum $minimum)"
    }
} catch {
    Add-Result 'OS build' 'Unknown' $_.Exception.Message
}

# ActiveStore is used because the default store can say NotConfigured and miss settings applied by policy.
try {
    $profiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop)
    $off = @($profiles | Where-Object { $_.Enabled -ne 'True' })
    if ($profiles.Count -eq 0) { Add-Result 'Firewall' 'Unknown' 'No firewall profiles returned' }
    elseif ($off.Count -eq 0)  { Add-Result 'Firewall' 'Compliant' "On for: $($profiles.Name -join ', ')" }
    else                       { Add-Result 'Firewall' 'NonCompliant' "Off for: $($off.Name -join ', ')" }
} catch {
    Add-Result 'Firewall' 'Unknown' $_.Exception.Message
}

# Defender gets its own result because a policy can require Defender itself, not just any antivirus.
try {
    $mp = Get-MpComputerStatus -ErrorAction Stop
    if ($mp.AntivirusEnabled -and $mp.RealTimeProtectionEnabled) {
        Add-Result 'Defender' 'Compliant' "Real-time protection on, signatures $($mp.AntivirusSignatureAge) day(s) old"
    } else {
        Add-Result 'Defender' 'NonCompliant' "Antivirus or real-time protection is off (mode: $($mp.AMRunningMode))"
    }
} catch {
    Add-Result 'Defender' 'Unknown' $_.Exception.Message
}

# Security Center is checked too because Intune's general Antivirus setting accepts other registered products.
try {
    $av = @(Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntiVirusProduct)
    # Microsoft doesn't document productState, so this widely used "on" bit (0x1000) is a best guess.
    $avOn = @($av | Where-Object { $_.productState -band 0x1000 })
    if ($avOn.Count -gt 0) { Add-Result 'Antivirus (any)' 'Compliant' "On: $($avOn.displayName -join ', ')" }
    else                   { Add-Result 'Antivirus (any)' 'NonCompliant' 'No registered antivirus reports as on' }
} catch {
    Add-Result 'Antivirus (any)' 'Unknown' $_.Exception.Message
}

# Protection status is judged, not encryption, because a suspended drive is encrypted but unprotected.
if (-not $isAdmin) {
    Add-Result 'BitLocker' 'Unknown' $needAdmin
} else {
    try {
        $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop
        $blDetail = "$env:SystemDrive protection $($bl.ProtectionStatus), $($bl.VolumeStatus)"
        if ($bl.ProtectionStatus -eq 'On')      { Add-Result 'BitLocker' 'Compliant' $blDetail }
        elseif ($bl.ProtectionStatus -eq 'Off') { Add-Result 'BitLocker' 'NonCompliant' $blDetail }
        else                                    { Add-Result 'BitLocker' 'Unknown' $blDetail }
    } catch {
        Add-Result 'BitLocker' 'Unknown' $_.Exception.Message
    }
}

# Legacy BIOS gets its own catch because there the cmdlet throws, yet the answer is known: no Secure Boot.
if (-not $isAdmin) {
    Add-Result 'Secure Boot' 'Unknown' $needAdmin
} else {
    try {
        if (Confirm-SecureBootUEFI) { Add-Result 'Secure Boot' 'Compliant' 'On' }
        else                        { Add-Result 'Secure Boot' 'NonCompliant' 'Supported but off' }
    } catch [System.PlatformNotSupportedException] {
        Add-Result 'Secure Boot' 'NonCompliant' 'Not supported (legacy BIOS mode)'
    } catch {
        Add-Result 'Secure Boot' 'Unknown' $_.Exception.Message
    }
}

# Win32_Tpm is read as well because Get-Tpm doesn't give the spec version, and 1.2 chips would pass unnoticed.
if (-not $isAdmin) {
    Add-Result 'TPM' 'Unknown' $needAdmin
} else {
    try {
        $tpm = Get-Tpm
        if ($null -eq $tpm.TpmPresent) {
            Add-Result 'TPM' 'Unknown' 'Get-Tpm returned no data'
        } elseif (-not $tpm.TpmPresent) {
            Add-Result 'TPM' 'NonCompliant' 'No TPM found (it may be turned off in firmware)'
        } else {
            $spec = (Get-CimInstance -Namespace 'root/CIMV2/Security/MicrosoftTpm' -ClassName Win32_Tpm).SpecVersion
            $tpmDetail = "Spec version $spec, ready: $($tpm.TpmReady)"
            if (-not $spec)                                 { Add-Result 'TPM' 'Unknown' 'TPM found, but its version could not be read' }
            elseif ($spec -like '2.0*' -and $tpm.TpmReady)  { Add-Result 'TPM' 'Compliant' $tpmDetail }
            else                                            { Add-Result 'TPM' 'NonCompliant' $tpmDetail }
        }
    } catch {
        Add-Result 'TPM' 'Unknown' $_.Exception.Message
    }
}

# Join state is Info because it isn't a compliance setting, but it helps explain why a device isn't evaluated.
try {
    $dsreg = @{}
    foreach ($line in (& dsregcmd.exe /status)) {
        if ($line -match '^\s*([A-Za-z0-9 ]+?)\s*:\s*(.*)$') { $dsreg[$Matches[1].Trim()] = $Matches[2].Trim() }
    }
    if (-not $dsreg['AzureAdJoined']) { Add-Result 'Entra join' 'Unknown' 'dsregcmd did not report a join state' }
    else { Add-Result 'Entra join' 'Info' "Entra joined: $($dsreg['AzureAdJoined']), domain joined: $($dsreg['DomainJoined']), registered: $($dsreg['WorkplaceJoined'])" }
} catch {
    Add-Result 'Entra join' 'Unknown' $_.Exception.Message
}

# Unknown blocks a LikelyCompliant verdict because a check that never ran must not look like a pass.
$failed  = @($results | Where-Object { $_.Status -eq 'NonCompliant' })
$unknown = @($results | Where-Object { $_.Status -eq 'Unknown' })
# The reminder is part of the row so it also reaches the CSV and anything pasted into a ticket.
$reminder = 'Intune has the final say.'
$verdictDetail = @(
    if ($failed.Count)  { "Failed: $($failed.Check -join ', ')" }
    if ($unknown.Count) { "Not checked: $($unknown.Check -join ', ')" }
) -join '. '
if ($failed.Count)      { Add-Result 'VERDICT' 'LikelyNonCompliant' "$verdictDetail. $reminder" }
elseif ($unknown.Count) { Add-Result 'VERDICT' 'Unknown' "$verdictDetail. $reminder" }
else                    { Add-Result 'VERDICT' 'LikelyCompliant' "All pass/fail checks passed. $reminder" }

# A failed export only warns because a bad path should not cost you the results on screen.
if ($ExportPath) {
    try {
        $results | Export-Csv -LiteralPath $ExportPath -NoTypeInformation -Encoding UTF8
    } catch {
        Write-Warning "CSV not saved: $($_.Exception.Message)"
    }
}

# Objects are returned instead of formatted text so the caller can filter them or export to CSV or JSON.
$results
