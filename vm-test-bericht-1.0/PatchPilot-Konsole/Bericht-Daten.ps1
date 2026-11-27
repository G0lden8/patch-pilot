#requires -Version 5.1
<#
=====================================================================
Bericht-Daten  (Patch Pilot Bericht 1.0, 27.11.2026)
=====================================================================
ZWECK
  Gemeinsamer Teil fuer Bericht-Einrichten, Bericht-Abgleich, Bericht-Audit-Pruefen und die
  Konsole (ab 0.3.0): Verbindung zur Datenbank, Audit-Eintrag, Ereignisprotokoll, verschluesselte
  Ablage des Lese-Zugangs, Ordnerrechte, Logzeilen.
  Nur Windows-Bordmittel: System.Data.SqlClient (.NET Framework), DPAPI, icacls.

AUDIT (Buddy 26./27.11.)
  Jede Aktion: wer (Windows-/AD-Kennung, setzt der SQL Server selbst), wann (Serverzeit), von welchem PC,
  fuer welchen PC, was, Details, Ergebnis. Schreiben nur ueber dbo.AuditEintrag.
  Ist die Datenbank nicht erreichbar, steht der Eintrag im Windows-Ereignisprotokoll (Anwendung,
  Quelle PatchPilot-Bericht, ID 110) inklusive Kennung - die Aktion ist damit trotzdem protokolliert.
=====================================================================
#>
$script:PPBVersion  = '1.0'
$script:PPBSource   = 'PatchPilot-Bericht'      # Quelle im Ereignisprotokoll "Anwendung"
$script:PPBTask     = 'PatchPilot-Bericht-Abgleich'
$script:PPBDefaults = [ordered]@{ SqlServer = '.\SQLEXPRESS'; Datenbank = 'PatchPilot'; Uhrzeit = '06:00'; BackupTage = 14; VerlaufTage = 400; AuditJahre = 5; BackupOrdner = '' }   # BackupOrdner leer = <Ordner>\Daten\Backup (Buddy 26.11.: vorerst gleicher Speicherort)

# ---------------- Einstellungen ----------------
function Read-PPBSettings([string]$Folder) {
    $s = [ordered]@{}; foreach ($k in $script:PPBDefaults.Keys) { $s[$k] = $script:PPBDefaults[$k] }
    $f = Join-Path $Folder 'Bericht-Einstellungen.json'
    if (Test-Path -LiteralPath $f) {
        try { $j = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json; foreach ($p in $j.PSObject.Properties) { if ($s.Contains($p.Name) -and $null -ne $p.Value -and [string]$p.Value -ne '') { $s[$p.Name] = $p.Value } } } catch { }
    }
    if ([int]$s.AuditJahre -lt 5) { $s.AuditJahre = 5 }   # nie kuerzer als 5 Jahre (Buddy 27.11.)
    if ([int]$s.BackupTage -lt 1) { $s.BackupTage = 14 }
    if ([int]$s.VerlaufTage -lt 30) { $s.VerlaufTage = 400 }
    return [pscustomobject]$s
}

# ---------------- Datenbank ----------------
function New-PPBConnString([string]$Server, [string]$Database, [string]$App) {
    $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $b['Data Source'] = $Server; $b['Initial Catalog'] = $Database; $b['Integrated Security'] = $true
    $b['Application Name'] = $App; $b['Connect Timeout'] = 10
    return $b.ConnectionString
}
# SQL ausfuehren. -Scalar: erster Wert; sonst Zeilen als Objekte. Parameter immer als @Name (keine Textverkettung).
function Invoke-PPBSql([string]$Conn, [string]$Sql, [hashtable]$P, [switch]$Scalar, [switch]$NonQuery, [int]$Timeout = 120) {
    $c = New-Object System.Data.SqlClient.SqlConnection $Conn
    try {
        $c.Open()
        $cmd = $c.CreateCommand(); $cmd.CommandText = $Sql; $cmd.CommandTimeout = $Timeout
        if ($P) { foreach ($k in $P.Keys) { $v = $P[$k]; if ($null -eq $v) { $v = [DBNull]::Value }; [void]$cmd.Parameters.AddWithValue('@' + $k, $v) } }
        if ($Scalar) { return $cmd.ExecuteScalar() }
        if ($NonQuery) { return $cmd.ExecuteNonQuery() }
        $t = New-Object System.Data.DataTable
        $r = $cmd.ExecuteReader(); $t.Load($r); $r.Close()
        $out = foreach ($row in $t.Rows) { $o = [ordered]@{}; foreach ($col in $t.Columns) { $v = $row[$col]; if ($v -is [DBNull]) { $v = $null }; $o[$col.ColumnName] = $v }; [pscustomobject]$o }
        return @($out)
    } finally { $c.Dispose() }
}
# T-SQL-Datei in Bloecke an "GO"-Zeilen trennen (wie sqlcmd)
function Split-PPBSqlBatches([string]$Text) {
    $parts = [regex]::Split($Text, '(?im)^\s*GO\s*$')
    return @($parts | Where-Object { $_.Trim() })
}

# ---------------- Ereignisprotokoll ----------------
# IDs: 100 Audit-Eintrag (Kopie), 110 Audit ohne Datenbank, 200 Abgleich ok, 201 Abgleich mit Fehlern, 210 Backup, 300 Audit-Datei
function Write-PPBEvent([int]$Id, [string]$Type, [string]$Text) {
    try { Write-EventLog -LogName Application -Source $script:PPBSource -EventId $Id -EntryType $Type -Message $Text -ErrorAction Stop; return $true } catch { return $false }
}

# ---------------- Audit ----------------
function Get-PPBWho { try { return [Security.Principal.WindowsIdentity]::GetCurrent().Name } catch { return ($env:USERDOMAIN + '\' + $env:USERNAME) } }
# Ein Audit-Eintrag. Rueckgabe: $true = in der Datenbank, $false = nur im Ereignisprotokoll (Datenbank nicht erreichbar)
function Write-PPBAudit([string]$Conn, [string]$FuerPC, [string]$Aktion, [string]$Details, [string]$Ergebnis, [string]$Programm) {
    $cut = { param($t, $n) $t = [string]$t; if ($t.Length -gt $n) { $t.Substring(0, $n) } else { $t } }
    $p = @{ FuerPC = (& $cut $FuerPC 64); Aktion = (& $cut $Aktion 80); Details = (& $cut $Details 1000); Ergebnis = (& $cut $Ergebnis 400); Programm = (& $cut $Programm 40) }
    $txt = 'Benutzer {0} | von {1} | fuer {2} | {3} | {4} | {5} | {6}' -f (Get-PPBWho), $env:COMPUTERNAME, $p.FuerPC, $p.Aktion, $p.Details, $p.Ergebnis, $p.Programm
    try {
        [void](Invoke-PPBSql $Conn 'EXEC dbo.AuditEintrag @FuerPC = @FuerPC, @Aktion = @Aktion, @Details = @Details, @Ergebnis = @Ergebnis, @Programm = @Programm' $p -Scalar -Timeout 30)
        [void](Write-PPBEvent 100 'Information' ('Audit: ' + $txt))
        return $true
    } catch {
        [void](Write-PPBEvent 110 'Warning' ('Audit-Datenbank nicht erreichbar (' + $_.Exception.Message + '). Eintrag nur hier: ' + $txt))
        return $false
    }
}
# Pruefsumme einer Audit-Zeile, genau wie dbo.AuditEintrag (UTF-16, SHA-256, klein geschrieben)
function Get-PPBAuditHash([string]$Prev, $Row) {
    $s = '{0}|{1}|{2}|{3}|{4}|{5}|{6}|{7}|{8}' -f $Prev, ([datetime]$Row.Zeit).ToString('yyyy-MM-dd HH:mm:ss'), $Row.Benutzer, $Row.VonPC, $Row.FuerPC, $Row.Aktion, $Row.Details, $Row.Ergebnis, $Row.Programm
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return (($sha.ComputeHash([Text.Encoding]::Unicode.GetBytes($s)) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $sha.Dispose() }
}
# Zeile fuer die Audit-Textdatei (Buddy 27.11.: wer, von welchem PC, fuer welchen PC, was, wann)
function Format-PPBAuditLine($Row) {
    $clean = { param($t) ([string]$t) -replace '[\r\n|]', ' ' }
    return ('{0} | {1} | von {2} | fuer {3} | {4} | {5} | {6} | {7} | Nr {8} | {9}' -f ([datetime]$Row.Zeit).ToString('yyyy-MM-dd HH:mm:ss'), (& $clean $Row.Benutzer), (& $clean $Row.VonPC), $(if ($Row.FuerPC) { & $clean $Row.FuerPC } else { '-' }), (& $clean $Row.Aktion), (& $clean $Row.Details), (& $clean $Row.Ergebnis), (& $clean $Row.Programm), $Row.Id, $Row.Pruefsumme)
}
# Kette pruefen. Rueckgabe: Liste der Fehler (leer = in Ordnung). Erste Zeile gilt als Anker.
function Test-PPBAuditChain($Rows) {
    $err = New-Object Collections.ArrayList
    $prev = $null
    foreach ($r in @($Rows | Sort-Object { [long]$_.Id })) {
        if ($null -eq $prev) {
            if ([long]$r.Id -eq 1) { $prev = '0' * 64 } else { $prev = [string]$r.Pruefsumme; continue }
        }
        $h = Get-PPBAuditHash $prev $r
        if ($h -ne [string]$r.Pruefsumme) { [void]$err.Add(('Nr {0} ({1}): Pruefsumme passt nicht - Zeile oder Vorzeile wurde veraendert oder geloescht' -f $r.Id, ([datetime]$r.Zeit).ToString('yyyy-MM-dd HH:mm:ss'))) }
        $prev = [string]$r.Pruefsumme
    }
    return @($err)
}

# ---------------- Geheimnis-Ablage (nur Administratoren + SYSTEM) ----------------
# Ordner: Vererbung aus, Vollzugriff nur Administratoren (S-1-5-32-544) und SYSTEM (S-1-5-18), sprachunabhaengig.
function Protect-PPBFolder([string]$Path, [string[]]$ExtraModify) {
    if (-not (Test-Path -LiteralPath $Path)) { [void](New-Item -ItemType Directory -Path $Path -Force) }
    $a = @($Path, '/inheritance:r', '/grant:r', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-18:(OI)(CI)F')
    foreach ($x in @($ExtraModify)) { if ($x) { $a += @('/grant:r', ($x + ':(OI)(CI)M')) } }
    $r = & icacls.exe @a 2>&1
    if ($LASTEXITCODE -ne 0) { throw ('Ordnerrechte fuer ' + $Path + ' nicht setzbar: ' + ($r -join ' ')) }
}
function Save-PPBSecret([string]$Path, $Object) {
    Add-Type -AssemblyName System.Security
    $b = [Text.Encoding]::UTF8.GetBytes(($Object | ConvertTo-Json -Compress))
    $e = [Security.Cryptography.ProtectedData]::Protect($b, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
    [IO.File]::WriteAllBytes($Path, $e)
}
function Read-PPBSecret([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    Add-Type -AssemblyName System.Security
    $b = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($Path), $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
    return ([Text.Encoding]::UTF8.GetString($b) | ConvertFrom-Json)
}

# ---------------- Logdatei (Form wie Patch Pilot: [Ablauf] Ausloeser | Ziel | Ergebnis) ----------------
function Write-PPBLog([string]$Folder, [string]$Prefix, [string]$Level, [string]$Text) {
    try {
        if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder -Force) }
        $f = Join-Path $Folder ('{0}_{1}.log' -f $Prefix, (Get-Date -Format 'yyyy-MM'))
        $l = '{0} {1} {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $(if ($Level) { "[$Level]" } else { '' }), $Text
        Add-Content -LiteralPath $f -Value $l.Replace('  ', ' ') -Encoding UTF8
    } catch { }
}

# ---------------- Zeilen fuer die Tabellen ----------------
$script:PPBColumns = @('PC', 'Organisation', 'Standort', 'Online', 'Ampel', 'Grund', 'Windows', 'Build', 'StichtagStatus', 'NeustartWindows',
    'Hersteller', 'Modell', 'Baugleich', 'PatchPilot', 'Meldung', 'LetzterLauf', 'LetzterErfolg', 'NaechsterLauf', 'Ergebnis', 'Fehltage',
    'Neustart', 'PauseBis', 'Notaus', 'Schalter', 'Citrix', 'UpdatesOk', 'UpdatesFehler', 'FeldJson')
# Zeile der Konsole (Merge-PPKRows) + Feldinhalt -> Spaltenwerte (Laengen wie in der Tabelle)
function ConvertTo-PPBValues($Row, $Json) {
    $cut = { param($t, $n) if ($null -eq $t) { return $null }; $t = [string]$t; if ($t.Length -gt $n) { $t.Substring(0, $n) } else { $t } }
    $pp = $null; if ($Json) { $p = $Json.PSObject.Properties['pp']; if ($p) { $pp = $p.Value } }
    $num = { param($v) $i = 0; if ([int]::TryParse([string]$v, [ref]$i)) { $i } else { $null } }
    $rp = $null; if ($Json -and $Json.PSObject.Properties['rp']) { $rp = ([string]$Json.rp -eq 'True') }
    $mz = $null; if ($Row.Meldung) { $d = [datetime]::MinValue; if ([datetime]::TryParseExact([string]$Row.Meldung, 'yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$d)) { $mz = $d } }
    $okN = $null; $failN = $null
    if ($Json) { if ($Json.PSObject.Properties['ok']) { $okN = @($Json.ok | Where-Object { $_ }).Count }; if ($Json.PSObject.Properties['fail']) { $failN = @($Json.fail | Where-Object { $_ }).Count } }
    $raw = $null; if ($Json) { $raw = $Json | ConvertTo-Json -Depth 12 -Compress }
    return [ordered]@{
        PC = (& $cut $Row.PC 64); Organisation = (& $cut $Row.Organisation 128); Standort = (& $cut $Row.Standort 128); Online = (& $cut $Row.Online 40)
        Ampel = (& $cut $Row.Ampel 8); Grund = (& $cut $Row.Grund 2000); Windows = (& $cut $Row.Windows 40); Build = (& $cut ([string]$Row.Build) 20)
        StichtagStatus = $(if ($Json -and $Json.PSObject.Properties['ws']) { & $cut $Json.ws 30 } else { $null }); NeustartWindows = $rp
        Hersteller = (& $cut $Row.Hersteller 80); Modell = (& $cut $Row.Modell 120); Baugleich = (& $cut $Row.Baugleich 200); PatchPilot = (& $cut $Row.PatchPilot 20)
        Meldung = $mz; LetzterLauf = (& $cut $Row.LetzterLauf 20); LetzterErfolg = $(if ($pp -and $pp.PSObject.Properties['lok']) { & $cut $pp.lok 20 } else { $null })
        NaechsterLauf = (& $cut $Row.NaechsterLauf 20); Ergebnis = (& $cut $Row.Ergebnis 400); Fehltage = (& $num $Row.Fehltage)
        Neustart = (& $cut $Row.Neustart 20); PauseBis = (& $cut $Row.PauseBis 20); Notaus = (& $cut $Row.Notaus 20); Schalter = (& $cut $Row.Schalter 20)
        Citrix = (& $cut $Row.Citrix 80); UpdatesOk = $okN; UpdatesFehler = $failN; FeldJson = $raw
    }
}
