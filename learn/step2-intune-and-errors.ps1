<#
    Step 2 of Get-EnrollmentHealth.ps1, for learning.

    Builds on step 1 ($dsreg from dsregcmd) and adds:
      A. Is the device enrolled in Intune?  (registry: HKLM:\SOFTWARE\Microsoft\Enrollments)
      B. How many MDM errors (Level 2) were logged in the last 7 days?

    Run it:  . .\learn\step2-intune-and-errors.ps1
#>

# Reuse step 1. The leading dot ("dot-sourcing") runs step 1 in THIS scope,
# so $dsreg still exists afterwards. Out-Null hides step 1's table.
. "$PSScriptRoot\step1-dsregcmd.ps1" | Out-Null


# ---------------------------------------------------------------------------
# A. Intune enrollment from the registry
# ---------------------------------------------------------------------------
# Every enrollment (Intune, work accounts, others) gets a subkey under
# Enrollments, named with a GUID. Intune's MDM enrollment is the one whose
# ProviderID value is 'MS DM Server'.
#
#   Get-ChildItem   lists the GUID subkeys
#   Get-ItemProperty reads each subkey's values (ProviderID, UPN, ...)
#   Where-Object    keeps only the Intune one
#
# -ErrorAction SilentlyContinue: on a PC that was never enrolled the key may be
# missing or some subkeys unreadable; that should mean "not enrolled", not a crash.
# @( ) makes the result an array even when there are 0 or 1 matches,
# so .Count always works.
$enrollments = @(
    Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Enrollments' -ErrorAction SilentlyContinue |
        Get-ItemProperty -ErrorAction SilentlyContinue |
        Where-Object { $_.ProviderID -eq 'MS DM Server' }
)

if ($enrollments.Count -gt 0) {
    $e = $enrollments[0]
    # PSChildName is the subkey name: the enrollment GUID.
    "Intune enrollment : YES"
    "  Enrolled as     : $($e.UPN)"
    "  Enrollment ID   : $($e.PSChildName)"
    "  EnrollmentState : $($e.EnrollmentState)   (1 = enrolled)"
} else {
    "Intune enrollment : NO (no 'MS DM Server' enrollment found)"
}


# ---------------------------------------------------------------------------
# B. MDM error events in the last 7 days
# ---------------------------------------------------------------------------
$logName = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'

# -FilterHashtable lets the event log do the filtering, which is much faster
# than reading every event and filtering in PowerShell.
#   Level 2   = Error   (1 = Critical, 3 = Warning, 4 = Information)
#   StartTime = only events newer than 7 days ago
$filter = @{
    LogName   = $logName
    Level     = 2
    StartTime = (Get-Date).AddDays(-7)
}

# The catch: when NOTHING matches, Get-WinEvent doesn't return an empty list,
# it throws "No events were found that match the specified selection criteria".
# So we catch that one case and treat it as 0. Any other error (for example the
# log doesn't exist on this PC) is reported instead of being hidden.
$errorCount = $null
try {
    $events = @(Get-WinEvent -FilterHashtable $filter -ErrorAction Stop)
    $errorCount = $events.Count
} catch {
    if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {
        $errorCount = 0
    } else {
        "MDM error count   : could not read the log ($($_.Exception.Message))"
    }
}

if ($null -ne $errorCount) {
    "MDM errors (7 days): $errorCount"
}

# Try it yourself after running:
#   $enrollments        # the raw registry values
#   $events | Select-Object TimeCreated, Id, Message -First 5
