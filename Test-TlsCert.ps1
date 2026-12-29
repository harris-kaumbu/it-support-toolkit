<#
.SYNOPSIS
    Checks the TLS certificate a server presents: name, trust and days left.
.DESCRIPTION
    Read-only: connects, reads the certificate and disconnects. It sends no password and no mail.
    Outputs one object with Host, Port, Status, DaysLeft, Expires and Detail.
    Status is one of:
      OK             Name matches, trusted, more than 30 days left
      EXPIRING SOON  Valid, but 30 days or less left
      EXPIRED        Past its expiry date
      WRONG NAME     Issued for a different host name
      NOT TRUSTED    This PC doesn't trust it, for example because it is self-signed
      TLS FAILED     The server answered, but no TLS session could be set up
      NO CONNECTION  DNS failed, or the port is closed, blocked or too slow
    STARTTLS ports such as 587, 25, 143 and 110 start unencrypted, so they return TLS FAILED.
    That doesn't mean the port or its certificate is faulty. Use 465, 993 or 995 where available.
    OK doesn't mean fully secure: revocation and old TLS versions are not checked.
.PARAMETER HostName
    Server to check, spelled the way clients connect to it, because the name is compared with the certificate.
.PARAMETER Port
    TCP port. Default 443.
.EXAMPLE
    .\Test-TlsCert.ps1 github.com
.EXAMPLE
    .\Test-TlsCert.ps1 -HostName imap.gmail.com -Port 993
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$HostName,
    [ValidateRange(1, 65535)][int]$Port = 443
)

$connectMs   = 10000   # Windows' own limit is about 21 seconds; much less than 10 fails slow but working servers
$handshakeMs = 10000   # stops a server that accepts the connection but never replies from hanging the script

$seen = @{ Errors = 'None'; Cert = $null }
$client = $null; $ssl = $null; $days = $null; $expires = $null; $detail = ''
$connected = $false

try {
    # One address per family is tried because a new TcpClient only speaks one, and IPv6 may exist in DNS but not work.
    $all = [Net.Dns]::GetHostAddresses($HostName)
    $addresses = @($all | Where-Object { $_.AddressFamily -eq 'InterNetwork' }   | Select-Object -First 1) +
                 @($all | Where-Object { $_.AddressFamily -eq 'InterNetworkV6' } | Select-Object -First 1)

    foreach ($address in $addresses) {
        $client = [Net.Sockets.TcpClient]::new($address.AddressFamily)
        try {
            if ($client.ConnectAsync($address, $Port).Wait($connectMs)) { $connected = $true; break }
            $detail = "No answer from $address within $($connectMs / 1000) seconds"
        } catch {
            $detail = $_.Exception.GetBaseException().Message
        }
        $client.Dispose()
    }

    if ($connected) {
        $client.ReceiveTimeout = $handshakeMs
        $client.SendTimeout    = $handshakeMs

        # Always returns true so that a bad certificate can be read and reported instead of ending the handshake.
        $check = [Net.Security.RemoteCertificateValidationCallback]{
            param($from, $cert, $chain, $errors)
            $seen.Errors = "$errors"
            $seen.Cert   = [Security.Cryptography.X509Certificates.X509Certificate2]::new($cert)
            $true
        }
        $ssl = [Net.Security.SslStream]::new($client.GetStream(), $false, $check)
        $ssl.AuthenticateAsClient($HostName)

        $now     = Get-Date
        $expires = $seen.Cert.NotAfter
        # Floor is used because [int] rounds, so a certificate that expired hours ago would show 0 days left.
        $days    = [int][math]::Floor(($expires - $now).TotalDays)
        $detail  = "Issued to $($seen.Cert.GetNameInfo('SimpleName', $false)) by $($seen.Cert.GetNameInfo('SimpleName', $true))"
        if ($seen.Errors -ne 'None') { $detail += ". Problems: $($seen.Errors)" }

        $status = if     ($seen.Errors -match 'NameMismatch') { 'WRONG NAME' }
                  elseif ($expires -lt $now)                  { 'EXPIRED' }
                  elseif ($seen.Errors -ne 'None')            { 'NOT TRUSTED' }
                  elseif ($days -le 30)                       { 'EXPIRING SOON' }
                  else                                        { 'OK' }
    } else {
        $status = 'NO CONNECTION'
    }
} catch {
    # Reaching the server first separates a TLS problem from a network one, so nobody chases the wrong fault.
    $status = if ($connected) { 'TLS FAILED' } else { 'NO CONNECTION' }
    $detail = $_.Exception.GetBaseException().Message
    if ($connected -and $Port -in 21, 25, 110, 143, 389, 587) {
        $detail += " Port $Port normally uses STARTTLS, which this script doesn't support."
    }
} finally {
    if ($ssl)    { $ssl.Dispose() }
    if ($client) { $client.Dispose() }
}

[pscustomobject]@{
    Host     = $HostName
    Port     = $Port
    Status   = $status
    DaysLeft = $days
    Expires  = $expires
    Detail   = $detail
}
