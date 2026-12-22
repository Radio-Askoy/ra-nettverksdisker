<#
.SYNOPSIS
    Mapper RA-Filserver-sharene på en Windows-maskin som IKKE er i AD/Intune.
    Idempotent: kan kjøres så ofte du vil – den fikser bare det som mangler.

.BRUK
    # Første gang (spør etter brukernavn/passord og lagrer det i Credential Manager):
    .\Map-RADrives.ps1

    # Sjekk bare (exit 0 = OK, 1 = noe mangler) – "detection"-modus:
    .\Map-RADrives.ps1 -DetectOnly

    # Legg inn en planlagt oppgave som kjører skriptet ved hver pålogging (selvreparerende):
    .\Map-RADrives.ps1 -InstallLogonTask

    # Kjør rett fra GitHub:
    irm https://raw.githubusercontent.com/<org>/<repo>/main/Map-RADrives.ps1 | iex

.MERK
    - Kjør som VANLIG bruker, ikke "Kjør som administrator". Mapper laget i en
      forhøyet økt vises ikke i Utforsker.
    - Ingen passord ligger i skriptet. De lagres kryptert per bruker i Windows Credential Manager.
#>
[CmdletBinding()]
param(
    [switch]$DetectOnly,
    [switch]$InstallLogonTask,
    [switch]$ResetCredential
)

# ---------- KONFIG (det eneste du normalt endrer) ----------
# Bruk gjerne FQDN eller IP hvis maskinen ikke klarer å slå opp kortnavnet uten AD/DNS-suffiks.
$Server = '192.168.99.60'   # RA-Filserver
$Drives = @(
    @{ Letter = 'V:'; Share = 'RA-Prosjektmappe' }
    @{ Letter = 'Y:'; Share = 'RA-Database'      }
    @{ Letter = 'Z:'; Share = 'RA-LOG'           }
)
# Ingen AD: lokale kontoer på filserveren. Brukernavn uten prefiks blir <server>\bruker.
$AccountPrefix = $Server
# -----------------------------------------------------------

$ErrorActionPreference = 'Stop'

function Test-Elevated {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-CurrentMappings {
    # Leser "net use" for å se hva som allerede er mappet i denne brukerøkten
    $map = @{}
    foreach ($line in (net use 2>$null)) {
        if ($line -match '^\s*(\S*)\s+([A-Z]:)\s+(\\\\\S+)') {
            $map[$Matches[2].ToUpper()] = @{ Status = $Matches[1]; Remote = $Matches[3] }
        }
    }
    $map
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Security;
public static class RACred {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct CREDENTIAL {
        public int Flags; public int Type; public string TargetName; public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public int CredentialBlobSize; public IntPtr CredentialBlob; public int Persist;
        public int AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName;
    }
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredWrite(ref CREDENTIAL cred, int flags);
    public static void Write(string target, string user, SecureString password) {
        var c = new CREDENTIAL();
        c.Type = 2;      // CRED_TYPE_DOMAIN_PASSWORD (samme som cmdkey /add)
        c.Persist = 3;   // CRED_PERSIST_ENTERPRISE
        c.TargetName = target;
        c.UserName = user;
        c.CredentialBlobSize = password.Length * 2;
        c.CredentialBlob = Marshal.SecureStringToGlobalAllocUnicode(password);
        try {
            if (!CredWrite(ref c, 0)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        } finally {
            Marshal.ZeroFreeGlobalAllocUnicode(c.CredentialBlob);
        }
    }
}
'@ -ErrorAction SilentlyContinue

function Test-CredentialStored {
    (cmdkey /list:$Server 2>$null) -match 'Target:'
}

function Save-Credential {
    $cred = Get-Credential -Message "Pålogging for \\$Server (lokal konto på filserveren)"
    if (-not $cred) { throw 'Avbrutt – ingen legitimasjon oppgitt.' }
    $user = $cred.UserName
    if ($user -notmatch '[\\@]') { $user = "$AccountPrefix\$user" }
    cmdkey /delete:$Server 2>$null | Out-Null
    # Skriver direkte via CredWrite-API-et, så passordet aldri havner på en kommandolinje
    [RACred]::Write($Server, $user, $cred.Password)
    Write-Host "Legitimasjon lagret i Credential Manager for $Server" -ForegroundColor Green
}

function Install-LogonTask {
    $target = Join-Path $env:LOCALAPPDATA 'RA\Map-RADrives.ps1'
    New-Item -ItemType Directory -Path (Split-Path $target) -Force | Out-Null
    if ($PSCommandPath) { Copy-Item $PSCommandPath $target -Force }
    else { throw 'Kjør skriptet fra fil (ikke via iex) for å installere logon-oppgaven.' }

    $action    = New-ScheduledTaskAction -Execute 'powershell.exe' `
                 -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$target`""
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $trigger.Delay = 'PT30S'   # gi nettverket litt tid (VPN/Wi-Fi)
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName 'RA - Map nettverksdisker' -Action $action -Trigger $trigger `
        -Principal $principal -Force | Out-Null
    Write-Host "Planlagt oppgave installert. Skript kopiert til $target" -ForegroundColor Green
}

# ---------- Hovedlogikk ----------
if ((Test-Elevated) -and -not $DetectOnly) {
    Write-Warning 'Du kjører som administrator. Mapper herfra vises ofte IKKE i Utforsker. Kjør i et vanlig PowerShell-vindu.'
}

if ($InstallLogonTask) { Install-LogonTask }

$current = Get-CurrentMappings
$missing = foreach ($d in $Drives) {
    $want = "\\$Server\$($d.Share)"
    $have = $current[$d.Letter]
    if (-not $have -or $have.Remote -ne $want -or $have.Status -eq 'Unavailable') { $d }
}

if ($DetectOnly) {
    if ($missing) { Write-Output "Mangler/feil: $(($missing | ForEach-Object Letter) -join ', ')"; exit 1 }
    Write-Output 'Alle disker er mappet.'; exit 0
}

if (-not $missing) { Write-Host 'Alle disker er allerede mappet.' -ForegroundColor Green; exit 0 }

if ($ResetCredential -or -not (Test-CredentialStored)) { Save-Credential }

if (-not (Test-Connection -ComputerName $Server -Count 1 -Quiet)) {
    Write-Warning "Får ikke kontakt med $Server (ping). Sjekk nettverk/VPN/DNS. Prøver likevel..."
}

$failed = @()
foreach ($d in $missing) {
    $remote = "\\$Server\$($d.Share)"
    net use $d.Letter /delete /y 2>$null | Out-Null
    $out = net use $d.Letter $remote /persistent:yes 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host "OK  $($d.Letter) -> $remote" -ForegroundColor Green
    } else {
        Write-Host "FEIL $($d.Letter) -> $remote : $out" -ForegroundColor Red
        $failed += $d.Letter
    }
}

if ($failed) {
    Write-Host "`nTips: feil passord? Kjør på nytt med -ResetCredential." -ForegroundColor Yellow
    exit 1
}
exit 0
