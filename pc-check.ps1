<#
.SYNOPSIS
    Collects basic PC information for a support ticket.
.DESCRIPTION
    Reports computer name, logged-in user, IP address(es), free disk space
    and last reboot time. Works in Windows PowerShell 5.1 and PowerShell 7+.
.PARAMETER OutFile
    Optional path to also save the report as a text file.
.EXAMPLE
    .\pc-check.ps1
.EXAMPLE
    .\pc-check.ps1 -OutFile "$env:USERPROFILE\Desktop\pc-check.txt"
#>
[CmdletBinding()]
param(
    [string]$OutFile
)

$ErrorActionPreference = 'Continue'

# Computer name
$computerName = $env:COMPUTERNAME

# Logged-in user (interactive console user; falls back to the user running the script)
$loggedInUser = $null
try {
    $loggedInUser = (Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).UserName
} catch { }
if (-not $loggedInUser) { $loggedInUser = "$env:USERDOMAIN\$env:USERNAME" }

# IPv4 addresses on adapters that are up (skips loopback and APIPA 169.254.x.x)
$ipAddresses = @()
try {
    $ipAddresses = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
        ForEach-Object { "{0} ({1})" -f $_.IPAddress, $_.InterfaceAlias }
} catch {
    $ipAddresses = Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = True' |
        ForEach-Object { $_.IPAddress | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' -and $_ -notlike '169.254.*' } }
}
if (-not $ipAddresses) { $ipAddresses = @('No IPv4 address found') }

# Free disk space on local fixed drives
$disks = Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType = 3' |
    ForEach-Object {
        $sizeGB = [math]::Round($_.Size / 1GB, 1)
        $freeGB = [math]::Round($_.FreeSpace / 1GB, 1)
        $pct    = if ($_.Size) { [math]::Round(($_.FreeSpace / $_.Size) * 100, 0) } else { 0 }
        "{0} {1} GB free of {2} GB ({3}% free)" -f $_.DeviceID, $freeGB, $sizeGB, $pct
    }

# Last reboot time and uptime
$os         = Get-CimInstance -ClassName Win32_OperatingSystem
$lastBoot   = $os.LastBootUpTime
$uptime     = (Get-Date) - $lastBoot
$uptimeText = "{0}d {1}h {2}m" -f $uptime.Days, $uptime.Hours, $uptime.Minutes

# Build report
$lines = @()
$lines += "===== PC Check - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ====="
$lines += "Computer name : $computerName"
$lines += "Logged-in user: $loggedInUser"
$lines += "OS            : $($os.Caption) (build $($os.BuildNumber))"
$lines += "IP address(es):"
$ipAddresses | ForEach-Object { $lines += "    $_" }
$lines += "Disk space    :"
$disks | ForEach-Object { $lines += "    $_" }
$lines += "Last reboot   : $($lastBoot.ToString('yyyy-MM-dd HH:mm:ss')) (up $uptimeText)"
$lines += "=" * 50

$report = $lines -join [Environment]::NewLine
Write-Output $report

if ($OutFile) {
    $report | Out-File -FilePath $OutFile -Encoding utf8
    Write-Output "Report saved to $OutFile"
}
