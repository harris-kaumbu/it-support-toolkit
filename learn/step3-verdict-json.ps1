<#
.SYNOPSIS
    Combines the enrollment checks into one object with a Verdict and outputs it as JSON.

.DESCRIPTION
    Step 3 of Get-EnrollmentHealth.ps1, for learning. Builds on:
      Step 1  dsregcmd /status parsed into $dsreg (join state, tenant)
      Step 2  Intune enrollment from the registry and the MDM error count

    The results go into a single [pscustomobject]. Its Verdict field follows
    these rules, checked in order (the first match wins):

      1. No 'MS DM Server' enrollment                       -> NotEnrolled
      2. Enrolled, but AzureAdJoined is not YES             -> EnrolledNotJoined
      3. Enrolled and joined, but MDM errors in the last
         7 days > 0, or the error log couldn't be read       -> NeedsAttention
      4. Enrolled, joined, 0 errors                         -> Healthy

    The object is written to the screen as JSON and, with -OutFile, saved to a
    file. Read-only: it changes nothing and doesn't need admin rights.

.PARAMETER OutFile
    Optional path to also save the JSON, for example to attach to a ticket.
    The file is written as UTF-8 without a byte order mark, which JSON tools expect.

.EXAMPLE
    .\learn\step3-verdict-json.ps1

    Shows the result as JSON on the screen.

.EXAMPLE
    .\learn\step3-verdict-json.ps1 -OutFile "$env:USERPROFILE\Desktop\enrollment.json"

    Shows the JSON and saves it to the Desktop.

.EXAMPLE
    $r = .\learn\step3-verdict-json.ps1 | ConvertFrom-Json
    $r.Verdict

    Turns the JSON back into an object so you can read single fields.

.OUTPUTS
    System.String. The result as a JSON document.

.NOTES
    Learning version. The finished tool is Get-EnrollmentHealth.ps1 in the toolkit root.
#>
[CmdletBinding()]
param(
    [string]$OutFile
)

# Reuse steps 1 and 2. Dot-sourcing (the leading dot) runs them in THIS scope,
# so their variables ($dsreg, $enrollments, $errorCount) are available below.
# Out-Null hides the text they print.
. "$PSScriptRoot\step2-intune-and-errors.ps1" | Out-Null   # step 2 loads step 1 itself


# ---------------------------------------------------------------------------
# Gather the facts into simple variables
# ---------------------------------------------------------------------------
$isJoined   = $dsreg['AzureAdJoined'] -eq 'YES'
$isEnrolled = $enrollments.Count -gt 0
$enrollment = if ($isEnrolled) { $enrollments[0] } else { $null }


# ---------------------------------------------------------------------------
# The verdict: the four rules, in order. if / elseif stops at the first match.
# ---------------------------------------------------------------------------
if (-not $isEnrolled) {
    $verdict = 'NotEnrolled'
    $reason  = "No 'MS DM Server' enrollment in the registry"
}
elseif (-not $isJoined) {
    $verdict = 'EnrolledNotJoined'
    $reason  = "Enrolled in Intune, but AzureAdJoined is '$($dsreg['AzureAdJoined'])'"
}
elseif ($null -eq $errorCount -or $errorCount -gt 0) {
    $verdict = 'NeedsAttention'
    $reason  = if ($null -eq $errorCount) { 'Could not read the MDM event log' }
               else { "$errorCount MDM error(s) in the last 7 days" }
}
else {
    $verdict = 'Healthy'
    $reason  = 'Enrolled, joined, no MDM errors in the last 7 days'
}


# ---------------------------------------------------------------------------
# One object holding everything
# ---------------------------------------------------------------------------
# [pscustomobject]@{ ... } keeps the fields in the order written here,
# which is also the order they appear in the JSON.
$result = [pscustomobject]@{
    ComputerName       = $env:COMPUTERNAME
    # ToString('o') gives an ISO 8601 date like 2026-12-22T14:05:00.0000000+02:00.
    # Without it, Windows PowerShell 5.1 writes dates as "\/Date(1766...)\/".
    CheckedAt          = (Get-Date).ToString('o')
    AzureAdJoined      = $isJoined
    DomainJoined       = $dsreg['DomainJoined'] -eq 'YES'
    TenantName         = $dsreg['TenantName']       # $null (JSON null) when not joined
    IntuneEnrolled     = $isEnrolled
    EnrolledUpn        = if ($enrollment) { $enrollment.UPN } else { $null }
    EnrollmentId       = if ($enrollment) { $enrollment.PSChildName } else { $null }
    EnrollmentState    = if ($enrollment) { $enrollment.EnrollmentState } else { $null }
    MdmErrorsLast7Days = $errorCount                # $null when the log couldn't be read
    Verdict            = $verdict
    VerdictReason      = $reason
}


# ---------------------------------------------------------------------------
# Export to JSON
# ---------------------------------------------------------------------------
# -Depth matters when objects contain other objects (the default is only 2).
# This object is flat, but setting it avoids silent truncation if fields are added later.
$json = $result | ConvertTo-Json -Depth 5

if ($OutFile) {
    # Out-File -Encoding utf8 in PowerShell 5.1 adds a byte order mark (BOM),
    # which some JSON readers reject. WriteAllText with UTF8Encoding($false) doesn't.
    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
    [System.IO.File]::WriteAllText($fullPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "Saved to $fullPath"    # Write-Host so the message doesn't mix into the JSON output
}

$json
