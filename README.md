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

## Get-CompliancePrecheck.ps1

Checks a Windows PC against the settings an Intune compliance policy usually looks at. Use it when Intune marks a device noncompliant and you want to find the likely cause quickly.

Each check is marked `Compliant`, `NonCompliant`, `Unknown` (could not be checked) or `Info` (not a pass or fail). The last row is the verdict: `LikelyCompliant`, `LikelyNonCompliant` or `Unknown`. Intune has the final say.

| Check | What it looks at |
|---|---|
| OS build | The Windows build, compared with `-MinOSBuild` if you give one |
| Firewall | Whether the Domain, Private and Public profiles are all on |
| Defender | Whether Defender antivirus and real-time protection are on |
| Antivirus (any) | Whether any antivirus registered with Windows reports as on |
| BitLocker | Whether protection is on for the system drive |
| Secure Boot | Whether it's supported and on |
| TPM | Whether a TPM 2.0 chip is present and ready |
| Entra join | Entra joined, domain joined or registered (information only) |

It changes no settings, and only writes a file if you use `-ExportPath`. Run PowerShell as administrator, otherwise BitLocker, Secure Boot and TPM show as `Unknown`.

### How to run it

```powershell
.\Get-CompliancePrecheck.ps1
.\Get-CompliancePrecheck.ps1 -MinOSBuild 26100   # use the minimum build from the policy
.\Get-CompliancePrecheck.ps1 -ExportPath "$env:USERPROFILE\Desktop\precheck.csv"
```

## Test-TlsCert.ps1

Checks the TLS certificate a server presents: whether the name matches, whether this PC trusts it, and how many days are left. Use it for browser certificate warnings, mail connection errors or renewal checks.

| Status | Meaning |
|---|---|
| `OK` | Name matches, trusted, more than 30 days left |
| `EXPIRING SOON` | Valid, but 30 days or less left |
| `EXPIRED` | Past its expiry date |
| `WRONG NAME` | Issued for a different host name |
| `NOT TRUSTED` | This PC doesn't trust it, for example because it's self-signed |
| `TLS FAILED` | The server answered, but no TLS session could be set up |
| `NO CONNECTION` | DNS failed, or the port is closed, blocked or too slow |

The `Detail` column shows who the certificate was issued to and by, or the actual error.

It only reads the certificate and sends no password or mail. It doesn't need admin rights.

### How to run it

```powershell
.\Test-TlsCert.ps1 github.com
.\Test-TlsCert.ps1 -HostName imap.gmail.com -Port 993
```

### Limits

- **STARTTLS isn't supported.** Ports such as 587, 25, 143 and 110 return `TLS FAILED` even when they work. Use 465, 993 or 995 where available.
- **`OK` doesn't mean fully secure.** It doesn't check for revoked certificates or old TLS versions.
- **A slow server can show `NO CONNECTION`.** Run it again before you rely on that result.
