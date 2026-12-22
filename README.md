# RA nettverksdisker

Mapper RA-Filserver (`\\192.168.99.60`) på Windows-maskiner som ikke er i AD/Intune.

| Disk | Share |
|------|-------|
| V: | `\\192.168.99.60\RA-Prosjektmappe` |
| Y: | `\\192.168.99.60\RA-Database` |
| Z: | `\\192.168.99.60\RA-LOG` |

## Bruk

Kjør i et **vanlig** PowerShell-vindu (ikke som administrator):

Repoet er privat, så henting rett fra GitHub krever et token med lesetilgang
(fine-grained PAT med *Contents: Read* på dette repoet):

```powershell
$h = @{ Authorization = "token <PAT>" }
irm -Headers $h https://raw.githubusercontent.com/Mongstaen/ra-nettverksdisker/main/Map-RADrives.ps1 | iex
```

Eller last ned `Map-RADrives.ps1` og kjør:

| Kommando | Hva den gjør |
|----------|--------------|
| `.\Map-RADrives.ps1` | Mapper det som mangler. Spør etter brukernavn/passord første gang. |
| `.\Map-RADrives.ps1 -DetectOnly` | Sjekker bare. Exit 0 = OK, 1 = noe mangler. |
| `.\Map-RADrives.ps1 -InstallLogonTask` | Installerer planlagt oppgave som reparerer ved hver pålogging. |
| `.\Map-RADrives.ps1 -ResetCredential` | Ber om nytt passord (f.eks. etter passordbytte). |

Passord lagres kun lokalt i Windows Credential Manager, aldri i repoet.

## Endre disker

Rediger `$Server` og `$Drives` øverst i skriptet.
