#requires -Version 5.1
<#
=====================================================================
Bericht-Audit-Pruefen  (Patch Pilot Bericht 1.0, 27.11.2026)
=====================================================================
ZWECK
  Prueft fuer Audits, ob das Audit-Protokoll unveraendert ist:
  1. Datenbank: Pruefsummen-Kette aller Zeilen (jede Zeile enthaelt die Pruefsumme der Zeile davor).
  2. Textdateien Logs\Audit\Audit_yyyy-MM.txt: jede Zeile muss mit Nr, Pruefsumme und Inhalt genau so
     in der Datenbank stehen; Zeilen der Datenbank, die in den Dateien fehlen, werden gemeldet.
  Ergebnis im Fenster und als Audit-Eintrag "Audit-Pruefung".
START
  Rechtsklick -> "Mit PowerShell ausfuehren" (Konto mit Leserecht auf die Datenbank, z. B. Administrator).
=====================================================================
#>
param([string]$Ordner = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Bericht-Daten.ps1')
$problems = New-Object Collections.ArrayList
try {
    $S = Read-PPBSettings $Ordner
    $Conn = New-PPBConnString $S.SqlServer $S.Datenbank ('PatchPilot-Audit-Pruefen ' + $script:PPBVersion)
    $rows = @(Invoke-PPBSql $Conn 'SELECT Id, Zeit, Benutzer, VonPC, FuerPC, Aktion, Details, Ergebnis, Programm, Pruefsumme FROM dbo.Audit ORDER BY Id;')
    Write-Host ('Datenbank: {0} Audit-Zeilen' -f $rows.Count)
    foreach ($e in (Test-PPBAuditChain $rows)) { [void]$problems.Add('Datenbank ' + $e) }
    $ids = @{}; $lines = @{}; foreach ($r in $rows) { $ids[[long]$r.Id] = [string]$r.Pruefsumme; $lines[[long]$r.Id] = Format-PPBAuditLine $r }
    $seen = @{}
    $adir = Join-Path $Ordner 'Logs\Audit'
    foreach ($f in @(Get-ChildItem -LiteralPath $adir -Filter 'Audit_*.txt' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $nr = 0
        foreach ($l in (Get-Content -LiteralPath $f.FullName -Encoding UTF8)) {
            $nr++
            if ($l -like '#*' -or -not $l.Trim()) { continue }
            if ($l -notmatch '\| Nr (\d+) \| ([0-9a-f]{64})$') { [void]$problems.Add(('{0} Zeile {1}: unlesbar oder veraendert' -f $f.Name, $nr)); continue }
            $id = [long]$Matches[1]; $sum = $Matches[2]; $seen[$id] = $true
            if (-not $ids.ContainsKey($id)) { if ($rows.Count -gt 0 -and $id -lt [long]$rows[0].Id) { continue }; [void]$problems.Add(('{0} Zeile {1}: Nr {2} fehlt in der Datenbank' -f $f.Name, $nr, $id)) }
            elseif ($ids[$id] -ne $sum) { [void]$problems.Add(('{0} Zeile {1}: Nr {2} Pruefsumme anders als in der Datenbank' -f $f.Name, $nr, $id)) }
            elseif ($lines[$id] -cne $l) { [void]$problems.Add(('{0} Zeile {1}: Nr {2} Inhalt anders als in der Datenbank' -f $f.Name, $nr, $id)) }
        }
    }
    $bis = 0; try { $bis = [long](Invoke-PPBSql $Conn "SELECT Wert FROM dbo.Einstellungen WHERE Name = N'AuditDateiBisId';" -Scalar) } catch { }
    foreach ($r in $rows) { if ([long]$r.Id -le $bis -and -not $seen.ContainsKey([long]$r.Id)) { [void]$problems.Add(('Nr {0} ({1}) fehlt in den Textdateien' -f $r.Id, ([datetime]$r.Zeit).ToString('yyyy-MM-dd HH:mm:ss'))) } }
    if ($problems.Count -eq 0) { Write-Host 'ERGEBNIS: Audit-Protokoll unveraendert (Datenbank und Textdateien passen zusammen).' -ForegroundColor Green }
    else { Write-Host ('ERGEBNIS: {0} Auffaelligkeiten:' -f $problems.Count) -ForegroundColor Red; $problems | Select-Object -First 50 | ForEach-Object { Write-Host ('  - ' + $_) } }
    $res = $(if ($problems.Count -eq 0) { 'ok' } else { ('{0} Auffaelligkeiten: ' -f $problems.Count) + (($problems | Select-Object -First 3) -join '; ') })
    [void](Write-PPBAudit $Conn '' 'Audit-Pruefung' ('{0} Zeilen geprueft' -f $rows.Count) $res ('Audit-Pruefen ' + $script:PPBVersion))
} catch {
    Write-Host ('FEHLER: ' + $_.Exception.Message) -ForegroundColor Red
} finally {
    Read-Host 'Enter zum Schliessen'
}
