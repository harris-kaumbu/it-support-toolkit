<#
.SYNOPSIS
    Adds the last Intune sync time and the MDM device certificate to the enrollment check,
    and outputs everything as one JSON object with a Verdict.

.DESCRIPTION
    Step 4 of Get-EnrollmentHealth.ps1, for learning. Builds on step 2
    (join state, Intune enrollment, MDM error count) and adds:

      Last sync    When the device last talked to Intune successfully.
                   Read from the OMA-DM registry key first, then from the
                   enrollment's scheduled tasks if that key can't be read.
      Certificate  The MDM device certificate Intune issued at enrollment,
                   and how many days it has left.

    Verdict rules, checked in order (the first match wins):

      1. No 'MS DM Server' enrollment                -> NotEnrolled
      2. Enrolled, but AzureAdJoined is not YES      -> EnrolledNotJoined
      3. Enrolled and joined, but ANY of these:      -> NeedsAttention
           - MDM errors in the last 7 days, or the log couldn't be read
           - last sync more than 24 hours ago, or the sync time couldn't be read
           - no MDM certificate, or it expires within 30 days (or already has)
      4. None of the above                           -> Healthy

    Rule 3 now lists every problem it finds in Issues, not just the first.
    Read-only: changes nothing. Some sync-time sources need admin rights;
    when they can't be read, that is reported instead of guessed.

.PARAMETER OutFile
    Optional path to also save the JSON (UTF-8 without a byte order mark).

.PARAMETER MaxSyncAgeHours
    How old the last sync can be before it counts as a problem. Default 24.

.PARAMETER CertWarningDays
    How many days before expiry the certificate counts as a problem. Default 30.

.EXAMPLE
    .\learn\step4-sync-and-cert.ps1

.EXAMPLE
    .\learn\step4-sync-and-cert.ps1 -OutFile "$env:USERPROFILE\Desktop\enrollment.json"

.EXAMPLE
    (.\learn\step4-sync-and-cert.ps1 | ConvertFrom-Json).Issues

    Lists only the problems found.

.OUTPUTS
    System.String. The result as a JSON document.
#>
[CmdletBinding()]
param(
    [string]$OutFile,
    [int]$MaxSyncAgeHours = 24,
    [int]$CertWarningDays = 30
)

# ===========================================================================
# Helper functions
# Keeping the logic in small functions means it can be tested with sample
# values, without needing an enrolled PC. (See the "Try it yourself" notes.)
# ===========================================================================

function ConvertFrom-OmaDmTime {
    <#
    .SYNOPSIS
        Turns an OMA-DM time string like '20261222T081530Z' into a local [datetime].
        Returns $null if the text isn't in that format.
    #>
    param([string]$Text)
    if (-not $Text) { return $null }
    $parsed = [datetime]::MinValue
    # yyyyMMdd'T'HHmmss'Z'  -> the T and Z are literal letters, so they're quoted.
    # AssumeUniversal + AdjustToUniversal reads it as UTC; ToLocalTime() converts for display.
    $ok = [datetime]::TryParseExact($Text, "yyyyMMdd'T'HHmmss'Z'",
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal',
            [ref]$parsed)
    if ($ok) { return $parsed.ToLocalTime() } else { return $null }
}

function Get-LastIntuneSync {
    <#
    .SYNOPSIS
        Finds the last successful Intune sync for an enrollment ID.
        Returns an object with Time (or $null) and Source (where it came from, or why it's unknown).
    #>
    param([string]$EnrollmentId)

    # Source 1: the OMA-DM account's connection info. ServerLastSuccessTime is the
    # last sync that actually worked (ServerLastAccessTime includes failed attempts).
    $connInfo = "HKLM:\SOFTWARE\Microsoft\Provisioning\OMADM\Accounts\$EnrollmentId\Protected\ConnInfo"
    try {
        $value = (Get-ItemProperty -Path $connInfo -ErrorAction Stop).ServerLastSuccessTime
        $time  = ConvertFrom-OmaDmTime $value
        if ($time) { return [pscustomobject]@{ Time = $time; Source = 'OMADM registry (ServerLastSuccessTime)' } }
    } catch {
        # Not found or access denied: fall through to source 2. Not hidden, just not final.
    }

    # Source 2: the enrollment client's scheduled tasks, which run the syncs.
    # LastRunTime means the task ran, not that the sync succeeded, so this is a fallback.
    try {
        $tasks = Get-ScheduledTask -TaskPath "\Microsoft\Windows\EnterpriseMgmt\$EnrollmentId\" -ErrorAction Stop
        $time = $tasks |
            ForEach-Object { (Get-ScheduledTaskInfo -InputObject $_ -ErrorAction Stop).LastRunTime } |
            Where-Object { $_ -and $_.Year -gt 2000 } |      # never-run tasks report year 1999
            Sort-Object -Descending | Select-Object -First 1
        if ($time) { return [pscustomobject]@{ Time = $time; Source = 'Scheduled task last run' } }
    } catch {
        return [pscustomobject]@{ Time = $null; Source = "Unknown: could not read sync tasks ($($_.Exception.Message))" }
    }

    return [pscustomobject]@{ Time = $null; Source = 'Unknown: no sync time recorded' }
}

function Find-MdmCertificate {
    <#
    .SYNOPSIS
        Finds the Intune MDM device certificate in the computer's certificate store.
    #>
    param([string]$Thumbprint)

    # Best match: the enrollment records the exact certificate it uses (DMPCertThumbPrint).
    if ($Thumbprint) {
        $cert = Get-Item -Path "Cert:\LocalMachine\My\$Thumbprint" -ErrorAction SilentlyContinue
        if ($cert) { return $cert }
        # SilentlyContinue is fine here: "not found" is an expected answer, and we
        # fall back to the issuer search below instead of trusting a $null.
    }
    # Fallback: newest certificate issued by Intune's MDM device CA.
    Get-ChildItem Cert:\LocalMachine\My -ErrorAction SilentlyContinue |
        Where-Object { $_.Issuer -like '*Microsoft Intune MDM Device CA*' } |
        Sort-Object NotAfter -Descending | Select-Object -First 1
}

function Get-CertProblem {
    <#
    .SYNOPSIS
        Returns a problem description for a certificate, or $null if it's fine.
    #>
    param($Certificate, [int]$WarningDays, [datetime]$Now = (Get-Date))
    if (-not $Certificate) { return 'No Intune MDM device certificate found' }
    $daysLeft = [int][math]::Floor(($Certificate.NotAfter - $Now).TotalDays)
    if ($daysLeft -lt 0)            { return "MDM certificate expired on $($Certificate.NotAfter.ToString('yyyy-MM-dd')); the device must re-enroll" }
    if ($daysLeft -lt $WarningDays) { return "MDM certificate expires in $daysLeft days ($($Certificate.NotAfter.ToString('yyyy-MM-dd')))" }
    return $null
}

function Get-SyncProblem {
    <#
    .SYNOPSIS
        Returns a problem description for the last sync, or $null if it's recent enough.
    #>
    param($Sync, [int]$MaxAgeHours, [datetime]$Now = (Get-Date))
    if (-not $Sync.Time) { return "Last sync time unknown ($($Sync.Source))" }
    $hours = ($Now - $Sync.Time).TotalHours
    if ($hours -gt $MaxAgeHours) { return ("Last sync was {0:N0} hours ago ({1:yyyy-MM-dd HH:mm})" -f $hours, $Sync.Time) }
    return $null
}


# ===========================================================================
# Gather the facts
# ===========================================================================

# Steps 1 and 2: $dsreg, $enrollments, $errorCount. Out-Null hides their text.
. "$PSScriptRoot\step2-intune-and-errors.ps1" | Out-Null

$isJoined   = $dsreg['AzureAdJoined'] -eq 'YES'
$isEnrolled = $enrollments.Count -gt 0
$enrollment = if ($isEnrolled) { $enrollments[0] } else { $null }

# New in step 4. Only meaningful for an enrolled device.
$sync = $null
$cert = $null
if ($isEnrolled) {
    $sync = Get-LastIntuneSync -EnrollmentId $enrollment.PSChildName
    $cert = Find-MdmCertificate -Thumbprint $enrollment.DMPCertThumbPrint
}


# ===========================================================================
# Verdict
# ===========================================================================
# Rule 3 collects EVERY problem into $issues, so one report shows them all.
$issues = New-Object System.Collections.Generic.List[string]

if (-not $isEnrolled) {
    $verdict = 'NotEnrolled'
    $issues.Add("No 'MS DM Server' enrollment in the registry")
}
elseif (-not $isJoined) {
    $verdict = 'EnrolledNotJoined'
    $issues.Add("Enrolled in Intune, but AzureAdJoined is '$($dsreg['AzureAdJoined'])'")
}
else {
    if ($null -eq $errorCount) { $issues.Add('Could not read the MDM event log') }
    elseif ($errorCount -gt 0) { $issues.Add("$errorCount MDM error(s) in the last 7 days") }

    $p = Get-SyncProblem -Sync $sync -MaxAgeHours $MaxSyncAgeHours
    if ($p) { $issues.Add($p) }

    $p = Get-CertProblem -Certificate $cert -WarningDays $CertWarningDays
    if ($p) { $issues.Add($p) }

    $verdict = if ($issues.Count -gt 0) { 'NeedsAttention' } else { 'Healthy' }
}


# ===========================================================================
# One object, exported to JSON
# ===========================================================================
function ConvertTo-IsoDate($d) { if ($d) { $d.ToString('o') } else { $null } }

$result = [pscustomobject]@{
    ComputerName       = $env:COMPUTERNAME
    CheckedAt          = ConvertTo-IsoDate (Get-Date)
    AzureAdJoined      = $isJoined
    DomainJoined       = $dsreg['DomainJoined'] -eq 'YES'
    TenantName         = $dsreg['TenantName']
    IntuneEnrolled     = $isEnrolled
    EnrolledUpn        = if ($enrollment) { $enrollment.UPN } else { $null }
    EnrollmentId       = if ($enrollment) { $enrollment.PSChildName } else { $null }
    EnrollmentState    = if ($enrollment) { $enrollment.EnrollmentState } else { $null }
    MdmErrorsLast7Days = $errorCount
    # New in step 4
    LastSyncTime       = if ($sync) { ConvertTo-IsoDate $sync.Time } else { $null }
    LastSyncSource     = if ($sync) { $sync.Source } else { $null }
    HoursSinceSync     = if ($sync -and $sync.Time) { [math]::Round(((Get-Date) - $sync.Time).TotalHours, 1) } else { $null }
    CertThumbprint     = if ($cert) { $cert.Thumbprint } else { $null }
    CertExpires        = if ($cert) { ConvertTo-IsoDate $cert.NotAfter } else { $null }
    CertDaysLeft       = if ($cert) { [int][math]::Floor(($cert.NotAfter - (Get-Date)).TotalDays) } else { $null }
    Verdict            = $verdict
    # Issues is a list inside the object. @() keeps it a JSON array even with one item.
    Issues             = @($issues)
}

# -Depth now matters: Issues is a nested array. At the default depth of 2 it
# would still fit, but any deeper nesting added later would turn into flat text.
$json = $result | ConvertTo-Json -Depth 5

if ($OutFile) {
    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
    [System.IO.File]::WriteAllText($fullPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "Saved to $fullPath"
}

$json

# Try it yourself (dot-source first: . .\learn\step4-sync-and-cert.ps1 | Out-Null):
#   ConvertFrom-OmaDmTime '20261222T081530Z'
#   Get-CertProblem -Certificate ([pscustomobject]@{ NotAfter = (Get-Date).AddDays(10) }) -WarningDays 30
#   Get-SyncProblem -Sync ([pscustomobject]@{ Time = (Get-Date).AddHours(-50); Source = 'test' }) -MaxAgeHours 24
