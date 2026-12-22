<#
.SYNOPSIS
    Mapper RA-Filserver-sharene paa en Windows-maskin som IKKE er i AD/Intune.
    Idempotent: kan kjoeres saa ofte du vil - den fikser bare det som mangler.

.DESCRIPTION
    Kjoer rett fra GitHub (vanlig PowerShell-vindu, IKKE som administrator):

        irm https://raw.githubusercontent.com/Radio-Askoy/ra-nettverksdisker/main/Map-RADrives.ps1 | iex

    Med parametere:

        & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Radio-Askoy/ra-nettverksdisker/main/Map-RADrives.ps1))) -InstallLogonTask

    -DetectOnly        Sjekker bare. Exit 0 = OK, 1 = noe mangler.
    -InstallLogonTask  Planlagt oppgave som reparerer ved hver paalogging.
    -ResetCredential   Ber om nytt passord (f.eks. etter passordbytte).

    Ingen passord ligger i skriptet. De lagres kryptert per bruker i Windows Credential Manager.

    NB: Fila skal vaere ren ASCII og uten BOM. Da virker den baade via irm | iex
    og som fil i Windows PowerShell 5.1.
#>
[CmdletBinding()]
param(
    [switch]$DetectOnly,
    [switch]$InstallLogonTask,
    [switch]$ResetCredential
)

# ---------- KONFIG (det eneste du normalt endrer) ----------
$Server = '192.168.99.60'   # RA-Filserver
$Drives = @(
    @{ Letter = 'V:'; Share = 'RA-Prosjektmappe' }
    @{ Letter = 'Y:'; Share = 'RA-Database'      }
    @{ Letter = 'Z:'; Share = 'RA-LOG'           }
)
# Ingen AD: lokale kontoer paa filserveren. Brukernavn uten prefiks blir <server>\bruker.
$AccountPrefix = $Server
$SourceUrl     = 'https://raw.githubusercontent.com/Radio-Askoy/ra-nettverksdisker/main/Map-RADrives.ps1'
$TaskName      = 'RA - Map nettverksdisker'
# -----------------------------------------------------------

# Credential Manager via Win32-API: spraakuavhengig, og passordet havner aldri paa en kommandolinje.
if (-not ('RACred' -as [type])) {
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
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredRead(string target, int type, int flags, out IntPtr cred);
    [DllImport("advapi32.dll")]
    static extern void CredFree(IntPtr cred);

    const int CRED_TYPE_DOMAIN_PASSWORD = 2;   // samme type som cmdkey /add
    const int CRED_PERSIST_ENTERPRISE   = 3;

    public static bool Exists(string target) {
        IntPtr p;
        if (!CredRead(target, CRED_TYPE_DOMAIN_PASSWORD, 0, out p)) return false;
        CredFree(p);
        return true;
    }
    public static void Write(string target, string user, SecureString password) {
        var c = new CREDENTIAL();
        c.Type = CRED_TYPE_DOMAIN_PASSWORD;
        c.Persist = CRED_PERSIST_ENTERPRISE;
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
'@
}

function Test-Elevated {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Save-Credential {
    $cred = Get-Credential -Message "Innlogging for \\$Server (lokal konto paa filserveren)"
    if (-not $cred) { throw 'Avbrutt - ingen brukernavn/passord oppgitt.' }
    $user = $cred.UserName
    if ($user -notmatch '[\\@]') { $user = "$AccountPrefix\$user" }
    [RACred]::Write($Server, $user, $cred.Password)
    Write-Host "Brukernavn/passord lagret i Credential Manager for $Server ($user)" -ForegroundColor Green
}

function Install-LogonTask {
    $target = Join-Path $env:LOCALAPPDATA 'RA\Map-RADrives.ps1'
    New-Item -ItemType Directory -Path (Split-Path $target) -Force | Out-Null
    if ($PSCommandPath) { Copy-Item $PSCommandPath $target -Force }
    else { Invoke-WebRequest -Uri $SourceUrl -OutFile $target -UseBasicParsing }

    $me        = "$env:USERDOMAIN\$env:USERNAME"
    $action    = New-ScheduledTaskAction -Execute 'powershell.exe' `
                 -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$target`""
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $me
    $trigger.Delay = 'PT30S'   # gi nettverket litt tid (Wi-Fi/VPN)
    $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Principal $principal -Force | Out-Null
    Write-Host "Planlagt oppgave '$TaskName' installert. Skript lagret i $target" -ForegroundColor Green
}

function Get-MissingDrives {
    # Get-SmbMapping gir Status som enum (OK/Unavailable/Disconnected) uansett Windows-spraak
    $current = @{}
    foreach ($m in @(Get-SmbMapping -ErrorAction SilentlyContinue)) {
        $current[$m.LocalPath.ToUpper()] = $m
    }
    foreach ($d in $Drives) {
        $want = "\\$Server\$($d.Share)"
        $have = $current[$d.Letter.ToUpper()]
        if (-not $have -or $have.RemotePath -ne $want -or "$($have.Status)" -ne 'OK') { $d }
    }
}

function Invoke-Main {
    $ErrorActionPreference = 'Stop'

    if (-not $DetectOnly -and (Test-Elevated)) {
        Write-Warning 'Dette vinduet kjoerer som administrator. Disker mappet herfra vises ofte IKKE i Utforsker. Bruk et vanlig PowerShell-vindu.'
    }

    if ($InstallLogonTask) { Install-LogonTask }

    $missing = @(Get-MissingDrives)

    if ($DetectOnly) {
        if ($missing) { Write-Host "Mangler/feil: $(($missing | ForEach-Object { $_.Letter }) -join ', ')"; return 1 }
        Write-Host 'Alle disker er mappet.'; return 0
    }

    if (-not $missing) { Write-Host 'Alle disker er allerede mappet.' -ForegroundColor Green; return 0 }

    if ($ResetCredential -or -not [RACred]::Exists($Server)) { Save-Credential }

    if (-not (Test-Connection -ComputerName $Server -Count 1 -Quiet)) {
        Write-Warning "Ingen kontakt med $Server (ping). Sjekk nettverket. Fortsetter likevel..."
    }

    $failed = @()
    foreach ($d in $missing) {
        $remote = "\\$Server\$($d.Share)"
        # Omdirigering inne i cmd: i PS 5.1 blir stderr fra native kommandoer ellers en stoppende feil
        cmd /c "net use $($d.Letter) /delete /y >nul 2>&1"
        $out = cmd /c "net use $($d.Letter) `"$remote`" /persistent:yes 2>&1"
        if ($LASTEXITCODE -eq 0) {
            Write-Host "OK   $($d.Letter) -> $remote" -ForegroundColor Green
        } else {
            Write-Host "FEIL $($d.Letter) -> $remote : $($out -join ' ')" -ForegroundColor Red
            $failed += $d.Letter
        }
    }

    if ($failed) {
        Write-Host "`nFeil passord? Start skriptet igjen med -ResetCredential." -ForegroundColor Yellow
        return 1
    }
    return 0
}

# Ingen 'exit' naar skriptet kjoeres via irm | iex - det ville lukket PowerShell-vinduet.
$rc = Invoke-Main
if ($PSCommandPath) { exit $rc }
