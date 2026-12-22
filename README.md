# netcad-toolkit

Small scripts for IT support work.

## pc-check.ps1

Collects basic information about a Windows PC so you can paste it into a support ticket.

It reports:

- **Computer name**
- **Logged-in user**: the interactive console user, or the user running the script if that can't be read
- **OS**: Windows edition and build number
- **IP address(es)**: IPv4 addresses with their adapter names. Loopback (`127.x`) and APIPA (`169.254.x`) addresses are skipped.
- **Disk space**: free and total space on each local fixed drive, with percent free
- **Last reboot**: the last boot time and how long the PC has been up

It only reads information and changes nothing on the PC. It doesn't need admin rights.

Works in Windows PowerShell 5.1 and PowerShell 7+.

### How to run it

Open PowerShell in this folder and run:

```powershell
.\pc-check.ps1
```

To also save the report to a text file, pass `-OutFile`:

```powershell
.\pc-check.ps1 -OutFile "$env:USERPROFILE\Desktop\pc-check.txt"
```

If PowerShell says running scripts is disabled on this system, allow it for the current window only and run the script again:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\pc-check.ps1
```

You can also run it without changing the policy:

```powershell
powershell -ExecutionPolicy Bypass -File .\pc-check.ps1
```

### Example output (pc-check.ps1)

```
===== PC Check - 2026-12-21 13:20:00 =====
Computer name : DESKTOP-ABC123
Logged-in user: DESKTOP-ABC123\jsmith
OS            : Microsoft Windows 11 Pro (build 26100)
IP address(es):
    192.168.1.42 (Wi-Fi)
Disk space    :
    C: 112.4 GB free of 475.8 GB (24% free)
Last reboot   : 2026-12-18 08:02:11 (up 3d 5h 17m)
==================================================
```

## Get-EnrollmentHealth.ps1

Checks whether a Windows PC is properly joined to Entra ID and enrolled in Intune. Use it when a device isn't getting policies or apps, or isn't showing up correctly in Intune.

Each check is marked `PASS`, `WARN`, `FAIL` or `INFO`, and the report ends with an overall result: `HEALTHY`, `NEEDS ATTENTION` or `UNHEALTHY`.

| Check | What it looks at |
|---|---|
| Join state | Entra ID joined, hybrid joined, domain joined or registered (from `dsregcmd /status`) |
| User sign-in token (PRT) | Whether the signed-in user has a Primary Refresh Token, needed for SSO and Intune check-in |
| Intune enrollment | The MDM enrollment in the registry and the account it was enrolled with |
| Last MDM sync | When the device last checked in with Intune |
| MDM device certificate | The Intune device certificate and how long until it expires |
| Services | Intune Management Extension and `dmwappushservice` |
| MDM errors | Errors in the device management event log over the last 7 days |

It also lists the tenant name, device ID and enrollment ID when they're available.

It only reads information and changes nothing. It doesn't need admin rights. Run it as the user who normally signs in to the PC, so the sign-in token check is accurate.

### How to run it

```powershell
.\Get-EnrollmentHealth.ps1
.\Get-EnrollmentHealth.ps1 -OutFile "$env:USERPROFILE\Desktop\enrollment-health.txt"
.\Get-EnrollmentHealth.ps1 -Days 30   # look back 30 days for MDM errors
```
