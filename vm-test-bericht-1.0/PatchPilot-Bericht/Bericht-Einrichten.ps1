#requires -Version 5.1
<#
=====================================================================
Bericht-Einrichten  (Patch Pilot Bericht 1.0, 27.11.2026)
=====================================================================
ZWECK
  Richtet die Bericht-Datenbank einmalig ein (mehrfach ausfuehrbar, vorhandene Daten bleiben):
  1. Ordner (Standard C:\PatchPilot-Bericht) mit Unterordnern Daten, Daten\Backup, Logs, Logs\Audit, Zugang.
     Rechte: nur Administratoren und SYSTEM; der SQL-Dienst darf in Daten schreiben (Datenbank + Backup).
  2. Programmdateien in den Ordner kopieren, Bericht-Einstellungen.json schreiben.
  3. Lese-Zugang NinjaOne (Scope "Monitoring") abfragen, pruefen und verschluesselt ablegen
     (Zugang\lese-zugang.bin, DPAPI des Rechners, Ordner nur Administratoren/SYSTEM).
  4. Datenbank PatchPilot in Daten anlegen, Tabellen/Sichten/Audit-Schutz/Rollen (Bericht-Datenbank.sql).
  5. Rechte: SYSTEM (geplante Aufgabe) schreibt; Administratoren und Konsolen-Bediener: lesen + Audit-Eintrag;
     optional AD-Gruppe nur lesen (Excel, Power BI usw.).
  6. Quelle PatchPilot-Bericht im Ereignisprotokoll "Anwendung".
  7. Geplante Aufgabe PatchPilot-Bericht-Abgleich, taeglich (Standard 06:00), unter SYSTEM.
  8. Konsole: liegt der Ordner PatchPilot-Konsole daneben (wie in der Liefer-ZIP), wird er nach
     C:\PatchPilot-Konsole kopiert (Benutzer nur lesen) und ein Symbol "Patch Pilot Konsole" auf den
     Desktop aller Benutzer gelegt.
  9. Audit-Eintrag "Einrichtung", danach automatisch erster Abgleich.
LESE-ZUGANG
  Hat der angemeldete Benutzer die Konsole schon eingerichtet, wird deren Lese-Zugang automatisch
  uebernommen (vor der UAC entschluesselt, als verschluesselte Uebergabedatei nur fuer diesen Benutzer und
  Administratoren, nach dem Lesen sofort geloescht). Sonst fragt das Skript einmal danach.
START
  Doppelklick auf Einrichten.bat (in der Liefer-ZIP) oder Rechtsklick -> "Mit PowerShell ausfuehren".
  Fragt per UAC nach Administratorrechten.
  Voraussetzung: SQL Server Express ist installiert (siehe Anleitung) und das Admin-Konto, mit dem
  dieses Skript laeuft, ist dort Administrator (sysadmin, passiert bei der Installation automatisch).
PARAMETER (alle optional)
  -Ordner C:\PatchPilot-Bericht  -Uhrzeit 06:00
  -SqlServer .\SQLEXPRESS  (leer = automatisch: SQLEXPRESS, sonst Standardinstanz, sonst andere Instanz)
  -Bediener "DOMAENE\benutzer"  (Windows-Konten/AD-Gruppen der Konsolen-Bediener, mehrere mit Komma;
                            leer = angemeldeter Benutzer)
  -Leser "DOMAENE\Gruppe-Bericht-Lesen"  (AD-Gruppe, die nur lesen darf; leer = keine)
  -NeuerZugang  (Lese-Zugang neu eingeben)
=====================================================================
#>
param([string]$Ordner = 'C:\PatchPilot-Bericht', [string]$SqlServer = '', [string]$Uhrzeit = '06:00',
      [string]$Bediener = '', [string]$Leser = '', [switch]$NeuerZugang, [string]$Uebergabe = '')
$ErrorActionPreference = 'Stop'

# ---- Administratorrechte (UAC) ----
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    if (-not $PSCommandPath) { Write-Host 'Bitte PowerShell als Administrator starten.'; Read-Host 'Enter'; return }
    $a = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -Ordner "{1}" -SqlServer "{2}" -Uhrzeit "{3}" -Bediener "{4}" -Leser "{5}"' -f $PSCommandPath, $Ordner, $SqlServer, $Uhrzeit, $Bediener, $Leser
    if ($NeuerZugang) { $a += ' -NeuerZugang' }
    # Lese-Zugang der Konsole dieses Benutzers uebernehmen (nach der UAC laeuft ein anderes Konto, das ihn nicht entschluesseln kann)
    $hand = ''
    if (-not $NeuerZugang) {
        try {
            . (Join-Path $PSScriptRoot 'Konsole-Daten.ps1'); . (Join-Path $PSScriptRoot 'Bericht-Daten.ps1')
            $k = Read-PPKAccess
            if ($k -and $k.Cred) {
                $hand = Join-Path $env:TEMP ('PPB-Uebergabe-' + [guid]::NewGuid().ToString('N') + '.bin')
                [IO.File]::WriteAllBytes($hand, [byte[]]@())
                $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
                [void](& icacls.exe $hand /inheritance:r /grant:r ('*' + $me + ':F') '*S-1-5-32-544:F' '*S-1-5-18:F' 2>&1)
                Save-PPBSecret $hand ([pscustomobject]@{ inst = $k.Instance; cid = $k.Cred.UserName; sec = $k.Cred.GetNetworkCredential().Password })
                $a += (' -Uebergabe "{0}"' -f $hand)
                Write-Host 'Lese-Zugang der Konsole gefunden, wird uebernommen.'
            }
        } catch { if ($hand) { Remove-Item -LiteralPath $hand -Force -ErrorAction SilentlyContinue }; $hand = '' }
    }
    try { Start-Process powershell.exe -ArgumentList $a -Verb RunAs | Out-Null }
    catch { if ($hand) { Remove-Item -LiteralPath $hand -Force -ErrorAction SilentlyContinue }; Write-Host 'UAC abgelehnt: Einrichtung nicht gestartet.'; Read-Host 'Enter' }
    return
}

$Src = $PSScriptRoot
. (Join-Path $Src 'Konsole-Daten.ps1')
. (Join-Path $Src 'Bericht-Daten.ps1')
$LogDir = Join-Path $Ordner 'Logs'
function Say([string]$t, [string]$c = 'Gray') { Write-Host $t -ForegroundColor $c; Write-PPBLog $LogDir 'Einrichtung' '' ('[Einrichtung] ' + (Get-PPBWho) + ' | ' + $t) }
function Get-PPBAccountName([string]$Sid) { return (New-Object Security.Principal.SecurityIdentifier $Sid).Translate([Security.Principal.NTAccount]).Value }

try {
    Write-Host ('Patch Pilot Bericht {0} - Einrichtung' -f $script:PPBVersion) -ForegroundColor Cyan
    if ($Uhrzeit -notmatch '^\d{1,2}:\d{2}$') { throw 'Uhrzeit bitte als HH:MM angeben, z. B. 06:00.' }

    # ---- SQL-Instanz finden: ohne -SqlServer automatisch (SQLEXPRESS bevorzugt, sonst Standardinstanz, sonst einzige benannte) ----
    if (-not $SqlServer) {
        $all = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'MSSQLSERVER' -or $_.Name -like 'MSSQL$*' })
        $pick = @($all | Where-Object { $_.Name -eq 'MSSQL$SQLEXPRESS' }) + @($all | Where-Object { $_.Name -eq 'MSSQLSERVER' }) + @($all | Where-Object { $_.Name -like 'MSSQL$*' -and $_.Name -ne 'MSSQL$SQLEXPRESS' })
        if ($pick.Count -eq 0) { throw 'Kein SQL Server auf diesem Rechner gefunden. Bitte zuerst SQL Server Express installieren (siehe Anleitung).' }
        $SqlServer = $(if ($pick[0].Name -eq 'MSSQLSERVER') { '.' } else { '.\' + $pick[0].Name.Substring(6) })
        Say ("SQL Server gefunden: {0}{1}" -f $SqlServer, $(if ($all.Count -gt 1) { " (von $($all.Count) Instanzen, SQLEXPRESS bevorzugt)" } else { '' }))
    }
    # ---- SQL-Dienst finden (fuer Ordnerrechte) ----
    $inst = 'MSSQLSERVER'; if ($SqlServer -match '\\(.+)$') { $inst = $Matches[1] }
    $svcName = $(if ($inst -eq 'MSSQLSERVER') { 'MSSQLSERVER' } else { 'MSSQL$' + $inst })
    $svc = Get-CimInstance Win32_Service -Filter ("Name='{0}'" -f $svcName) -ErrorAction SilentlyContinue
    if (-not $svc) { throw ("SQL-Dienst '{0}' nicht gefunden. Ist SQL Server Express installiert (Instanz {1})?" -f $svcName, $inst) }
    if ($svc.State -ne 'Running') { Start-Service -Name $svcName; Say "SQL-Dienst $svcName gestartet." }
    $svcAcc = [string]$svc.StartName
    Say ("SQL-Dienst: {0} (Konto {1})" -f $svcName, $svcAcc)

    # ---- 1. Ordner + Rechte ----
    Protect-PPBFolder $Ordner
    foreach ($d in 'Daten', 'Daten\Backup', 'Logs', 'Logs\Audit', 'Zugang') { $p = Join-Path $Ordner $d; if (-not (Test-Path -LiteralPath $p)) { [void](New-Item -ItemType Directory -Path $p) } }
    $r = & icacls.exe (Join-Path $Ordner 'Daten') /grant ($svcAcc + ':(OI)(CI)M') 2>&1
    if ($LASTEXITCODE -ne 0) { throw ('SQL-Dienst bekommt kein Schreibrecht auf Daten: ' + ($r -join ' ')) }
    Say "Ordner $Ordner angelegt (nur Administratoren und SYSTEM, SQL-Dienst darf in Daten schreiben)."

    # ---- 2. Dateien + Einstellungen ----
    if ((Resolve-Path $Src).Path.TrimEnd('\') -ne (Resolve-Path $Ordner).Path.TrimEnd('\')) {
        foreach ($f in 'Bericht-Daten.ps1', 'Bericht-Abgleich.ps1', 'Bericht-Audit-Pruefen.ps1', 'Bericht-Einrichten.ps1', 'Bericht-Datenbank.sql', 'Konsole-Daten.ps1') {
            Copy-Item -LiteralPath (Join-Path $Src $f) -Destination (Join-Path $Ordner $f) -Force
        }
        Say 'Programmdateien kopiert.'
    }
    $S = Read-PPBSettings $Ordner
    $S.SqlServer = $SqlServer; $S.Uhrzeit = $Uhrzeit
    $S | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Ordner 'Bericht-Einstellungen.json') -Encoding ASCII

    # ---- 3. Lese-Zugang ----
    $zf = Join-Path $Ordner 'Zugang\lese-zugang.bin'
    $z = $null; if (-not $NeuerZugang) { try { $z = Read-PPBSecret $zf } catch { $z = $null } }
    $u = $null
    if ($Uebergabe -and (Test-Path -LiteralPath $Uebergabe)) {
        try { $u = Read-PPBSecret $Uebergabe } catch { $u = $null }
        Remove-Item -LiteralPath $Uebergabe -Force -ErrorAction SilentlyContinue
    }
    if (-not $z -and $u -and $u.cid -and $u.sec) {
        $acc = [pscustomobject]@{ Instance = [string]$u.inst; Cred = (New-Object Management.Automation.PSCredential([string]$u.cid, (ConvertTo-SecureString ([string]$u.sec) -AsPlainText -Force))) }
        try { [void](Get-PPKToken $acc); Save-PPBSecret $zf ([pscustomobject]@{ inst = $acc.Instance; cid = [string]$u.cid; sec = [string]$u.sec }); $z = $true; Say ('Lese-Zugang der Konsole uebernommen, geprueft und verschluesselt gespeichert (Instanz {0}).' -f $acc.Instance) }
        catch { Say ('Lese-Zugang der Konsole abgelehnt (' + (Get-PPKErrorText $_) + '), bitte neu eingeben.') 'Yellow' }
        $u = $null
    }
    # Lese-Zugang aus Update_StatusQuo Script 2 uebernehmen (gleiche App, dort bewaehrt). Script 2 speichert ihn
    # per DPAPI fuer das Windows-Konto, mit dem es per UAC laeuft: %LOCALAPPDATA%\Update_StatusQuo\NinjaApiCredentials.dpapi
    $sq = Join-Path $env:LOCALAPPDATA 'Update_StatusQuo\NinjaApiCredentials.dpapi'
    if (-not $z -and (Test-Path -LiteralPath $sq)) {
        try {
            $j = Get-Content -LiteralPath $sq -Raw | ConvertFrom-Json
            $acc = [pscustomobject]@{ Instance = 'eu.ninjarmm.com'; Cred = (New-Object Management.Automation.PSCredential([string]$j.ClientId, ([string]$j.ClientSecret | ConvertTo-SecureString))) }
            [void](Get-PPKToken $acc)
            Save-PPBSecret $zf ([pscustomobject]@{ inst = $acc.Instance; cid = [string]$j.ClientId; sec = $acc.Cred.GetNetworkCredential().Password })
            $z = $true; Say 'Lese-Zugang aus Update_StatusQuo Script 2 uebernommen, geprueft und verschluesselt gespeichert.'
        } catch { Say ('Lese-Zugang aus Script 2 nicht nutzbar (' + $(if ($_.Exception.Response) { Get-PPKErrorText $_ } else { $_.Exception.Message }) + ').') 'Yellow' }
    }
    if (-not $z) {
        Write-Host ''
        Write-Host 'NinjaOne-Lese-Zugang (API-App mit Scope "Ueberwachen", Grant-Typ "Client-Anmeldeinformationen"). Den Zugang der Konsole koennen Sie wiederverwenden.' -ForegroundColor Yellow
        $i = (Read-Host 'Instanz [eu.ninjarmm.com]').Trim(); if (-not $i) { $i = 'eu.ninjarmm.com' }
        for ($try = 1; ; $try++) {
            $c = (Read-Host 'Client-ID').Trim()
            Write-Host 'Clientschluessel mit RECHTSKLICK einfuegen (Strg+V wird bei verdeckter Eingabe nicht immer uebernommen).' -ForegroundColor Gray
            $ss = Read-Host 'Clientschluessel' -AsSecureString
            $plain = (New-Object Management.Automation.PSCredential('x', $ss)).GetNetworkCredential().Password
            if ($plain -match '[\x00-\x1F]') { Say 'Im Clientschluessel steckt ein Steuerzeichen (z. B. Strg+V statt Text). Bitte mit Rechtsklick einfuegen.' 'Yellow'; $plain = $null; continue }
            Say ('Clientschluessel: {0} Zeichen eingegeben.' -f $plain.Length); $plain = $null
            $acc = [pscustomobject]@{ Instance = (ConvertTo-PPKInstance $i); Cred = (New-Object Management.Automation.PSCredential($c, $ss)) }
            try { [void](Get-PPKToken $acc); break }
            catch {
                $msg = Get-PPKErrorText $_
                if ($try -ge 5) { throw ('Lese-Zugang 5x abgelehnt: ' + $msg + '. Einrichten.bat spaeter erneut starten, bisherige Schritte bleiben erhalten.') }
                Say ('Lese-Zugang abgelehnt: ' + $msg) 'Yellow'
                if ($msg -like '400*') { Write-Host 'Den Grund von NinjaOne steht in [ ]. invalid_client = Client-ID oder Clientschluessel falsch (beim Einfuegen abgeschnitten?); unauthorized_client = App ohne Grant-Typ "Client-Anmeldeinformationen" (z. B. Notaus-App).' -ForegroundColor Yellow }
                Write-Host 'Bitte Client-ID und Clientschluessel der Lese-App pruefen (Scope "Ueberwachen", Grant-Typ "Client-Anmeldeinformationen") und erneut eingeben.' -ForegroundColor Yellow
            }
        }
        Save-PPBSecret $zf ([pscustomobject]@{ inst = $acc.Instance; cid = $c; sec = $acc.Cred.GetNetworkCredential().Password })
        Say ('Lese-Zugang geprueft und verschluesselt gespeichert (Instanz {0}).' -f $acc.Instance)
    } else { Say 'Lese-Zugang vorhanden, bleibt.' }

    # ---- 4. Datenbank ----
    $master = New-PPBConnString $SqlServer 'master' 'PatchPilot-Einrichtung'
    try { $ed = [string](Invoke-PPBSql $master "SELECT CAST(SERVERPROPERTY('Edition') AS NVARCHAR(128)) + N', Version ' + CAST(SERVERPROPERTY('ProductVersion') AS NVARCHAR(32))" -Scalar); Say ('SQL Server: ' + $ed)
          if ($ed -like '*Evaluation*') { Say 'ACHTUNG: Evaluation Edition laeuft nur 180 Tage ab Installation, danach startet der SQL-Dienst nicht mehr. Fuer den Dauerbetrieb SQL Server Express installieren (kostenlos).' 'Yellow' } } catch { throw ("SQL Server $SqlServer nicht erreichbar oder dieses Konto ($(Get-PPBWho)) ist dort kein Administrator: " + $_.Exception.Message) }
    $mdf = Join-Path $Ordner ('Daten\' + $S.Datenbank + '.mdf'); $ldf = Join-Path $Ordner ('Daten\' + $S.Datenbank + '_log.ldf')
    $sqlDb = @'
IF DB_ID(@db) IS NULL
BEGIN
    DECLARE @s NVARCHAR(MAX) = N'CREATE DATABASE ' + QUOTENAME(@db) + N' ON (NAME = ' + QUOTENAME(@db, '''') + N', FILENAME = N''' + REPLACE(@mdf, N'''', N'''''') +
        N''') LOG ON (NAME = ' + QUOTENAME(@db + N'_log', '''') + N', FILENAME = N''' + REPLACE(@ldf, N'''', N'''''') + N''')';
    EXEC (@s);
    SET @s = N'ALTER DATABASE ' + QUOTENAME(@db) + N' SET RECOVERY SIMPLE';
    EXEC (@s);
    SELECT 1;
END
ELSE SELECT 0;
'@
    $made = Invoke-PPBSql $master $sqlDb @{ db = [string]$S.Datenbank; mdf = $mdf; ldf = $ldf } -Scalar
    Say $(if ([int]$made -eq 1) { "Datenbank $($S.Datenbank) angelegt ($mdf)." } else { "Datenbank $($S.Datenbank) vorhanden, bleibt." })
    $db = New-PPBConnString $SqlServer $S.Datenbank 'PatchPilot-Einrichtung'
    $n = 0; foreach ($b in (Split-PPBSqlBatches (Get-Content -LiteralPath (Join-Path $Src 'Bericht-Datenbank.sql') -Raw))) { [void](Invoke-PPBSql $db $b -NonQuery); $n++ }
    Say "Tabellen, Sichten, Audit-Schutz und Rollen eingerichtet ($n Schritte)."

    # ---- 5. Rechte ----
    $sys = Get-PPBAccountName 'S-1-5-18'; $adm = Get-PPBAccountName 'S-1-5-32-544'
    if (-not $Bediener) {
        try { $o = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | Select-Object -First 1 | Invoke-CimMethod -MethodName GetOwner; if ($o.User) { $Bediener = $o.Domain + '\' + $o.User } } catch { }
    }
    $grants = New-Object Collections.ArrayList
    [void]$grants.Add(@($sys, @('PPB_Abgleich', 'db_backupoperator')))
    [void]$grants.Add(@($adm, @('PPB_Konsole')))
    foreach ($x in ($Bediener -split ',')) { if ($x.Trim()) { [void]$grants.Add(@($x.Trim(), @('PPB_Konsole'))) } }
    foreach ($x in ($Leser -split ',')) { if ($x.Trim()) { [void]$grants.Add(@($x.Trim(), @('PPB_Lesen'))) } }
    foreach ($g in $grants) {
        $name = [string]$g[0]
        [void](Invoke-PPBSql $master "IF SUSER_ID(@n) IS NULL BEGIN DECLARE @s NVARCHAR(400) = N'CREATE LOGIN ' + QUOTENAME(@n) + N' FROM WINDOWS'; EXEC (@s); END" @{ n = $name } -NonQuery)
        [void](Invoke-PPBSql $db "IF DATABASE_PRINCIPAL_ID(@n) IS NULL AND NOT EXISTS (SELECT 1 FROM sys.database_principals p JOIN sys.server_principals s ON s.sid = p.sid WHERE s.name = @n) BEGIN DECLARE @s NVARCHAR(400) = N'CREATE USER ' + QUOTENAME(@n) + N' FOR LOGIN ' + QUOTENAME(@n); EXEC (@s); END" @{ n = $name } -NonQuery)
        foreach ($role in $g[1]) {
            [void](Invoke-PPBSql $db "DECLARE @u SYSNAME = ISNULL((SELECT TOP (1) p.name FROM sys.database_principals p JOIN sys.server_principals s ON s.sid = p.sid WHERE s.name = @n), @n); IF IS_ROLEMEMBER(@r, @u) = 0 OR IS_ROLEMEMBER(@r, @u) IS NULL BEGIN DECLARE @s NVARCHAR(400) = N'ALTER ROLE ' + QUOTENAME(@r) + N' ADD MEMBER ' + QUOTENAME(@u); EXEC (@s); END" @{ n = $name; r = $role } -NonQuery)
        }
        Say ('Recht: {0} -> {1}' -f $name, ($g[1] -join ', '))
    }

    # ---- 6. Ereignisprotokoll ----
    if (-not [Diagnostics.EventLog]::SourceExists($script:PPBSource)) { New-EventLog -LogName Application -Source $script:PPBSource; Say "Ereignisprotokoll-Quelle $($script:PPBSource) angelegt." }

    # ---- 7. Geplante Aufgabe ----
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $Ordner 'Bericht-Abgleich.ps1')) -WorkingDirectory $Ordner
    $trg = New-ScheduledTaskTrigger -Daily -At ([datetime]::ParseExact($Uhrzeit.PadLeft(5, '0'), 'HH:mm', $null))
    $prn = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1) -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    [void](Register-ScheduledTask -TaskName $script:PPBTask -Action $act -Trigger $trg -Principal $prn -Settings $set -Description 'Patch Pilot Bericht: Updatestand aus NinjaOne in die Datenbank PatchPilot, Backup, Audit-Datei.' -Force)
    Say "Geplante Aufgabe $($script:PPBTask) taeglich um $Uhrzeit unter SYSTEM."

    # ---- 8. Konsole mitinstallieren (wenn der Ordner aus der Liefer-ZIP daneben liegt) ----
    $kSrc = Join-Path (Split-Path $Src -Parent) 'PatchPilot-Konsole'
    $kDst = Join-Path $env:SystemDrive 'PatchPilot-Konsole'
    if (Test-Path -LiteralPath (Join-Path $kSrc 'PatchPilot-Konsole.ps1')) {
        if (-not (Test-Path -LiteralPath $kDst)) { [void](New-Item -ItemType Directory -Path $kDst) }
        # Nur Administratoren/SYSTEM aendern, Benutzer lesen (Konsole-Aktion laeuft mit UAC, darf nicht austauschbar sein)
        $r = & icacls.exe $kDst /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' 2>&1
        if ($LASTEXITCODE -ne 0) { throw ('Ordnerrechte fuer ' + $kDst + ' nicht setzbar: ' + ($r -join ' ')) }
        Get-ChildItem -LiteralPath $kSrc -File | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $kDst $_.Name) -Force }
        ([pscustomobject]@{ SqlServer = $SqlServer; Datenbank = $S.Datenbank } | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $kDst 'Konsole-Einstellungen.json') -Encoding ASCII
        Get-ChildItem -LiteralPath $kDst -File | Unblock-File -ErrorAction SilentlyContinue
        $lnk = Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'Patch Pilot Konsole.lnk'
        $sh = New-Object -ComObject WScript.Shell; $l = $sh.CreateShortcut($lnk)
        $l.TargetPath = Join-Path $kDst 'Konsole-Starten.bat'; $l.WorkingDirectory = $kDst
        $l.IconLocation = (Join-Path $env:SystemRoot 'System32\shell32.dll') + ',238'; $l.Description = 'Patch Pilot Konsole'; $l.Save()
        Say "Konsole nach $kDst kopiert, Symbol 'Patch Pilot Konsole' auf dem Desktop."
    } else { Say 'Ordner PatchPilot-Konsole nicht neben PatchPilot-Bericht gefunden: Konsole nicht mitinstalliert.' 'Yellow' }

    # ---- 9. Audit + erster Abgleich ----
    $okA = Write-PPBAudit $db '' 'Einrichtung' ('Bericht ' + $script:PPBVersion + ', Ordner ' + $Ordner + ', Aufgabe ' + $Uhrzeit + ', Bediener ' + $Bediener + ', Leser ' + $Leser) 'ok' ('Einrichtung ' + $script:PPBVersion)
    Say $(if ($okA) { 'Audit-Eintrag geschrieben.' } else { 'Audit-Eintrag nur im Ereignisprotokoll (Datenbank nicht erreichbar).' })
    Write-Host ''
    if ($true) {
        Start-ScheduledTask -TaskName $script:PPBTask
        Say 'Abgleich gestartet, warte auf Ende (hoechstens 10 Minuten) ...'
        $t0 = Get-Date
        do { Start-Sleep -Seconds 5; $st = (Get-ScheduledTask -TaskName $script:PPBTask).State } while ($st -eq 'Running' -and ((Get-Date) - $t0).TotalMinutes -lt 10)
        $last = @(Invoke-PPBSql $db 'SELECT TOP (1) Start, Ende, Geraete, Ergebnis FROM dbo.Abgleiche ORDER BY Id DESC;')
        if ($last.Count -gt 0) { Say ('Abgleich: {0} PCs, Ergebnis: {1}' -f $last[0].Geraete, $last[0].Ergebnis) $(if ($last[0].Ergebnis -eq 'ok') { 'Green' } else { 'Yellow' }) }
        else { Say 'Kein Ergebnis gefunden. Bitte Logs\Abgleich_*.log ansehen.' 'Yellow' }
    }
    Write-Host ''
    Say 'Einrichtung fertig.' 'Green'
} catch {
    Say ('FEHLER: ' + $_.Exception.Message) 'Red'
} finally {
    Read-Host 'Enter zum Schliessen'
}
