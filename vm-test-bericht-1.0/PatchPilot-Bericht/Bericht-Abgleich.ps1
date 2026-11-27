#requires -Version 5.1
<#
=====================================================================
Bericht-Abgleich  (Patch Pilot Bericht 1.0, 27.11.2026)
=====================================================================
ZWECK
  Holt den Updatestand aller Windows-PCs aus NinjaOne (Feld updateStatusQuoData, nur lesen) und
  schreibt ihn in die Datenbank PatchPilot (Geraete, Verlauf, Updates). Danach: Aufraeumen,
  Datenbank-Backup, Audit-Eintrag, Audit-Textdatei.
START
  Geplante Aufgabe PatchPilot-Bericht-Abgleich (taeglich, Standard 06:00, unter SYSTEM).
  Oder Konsole: Knopf "Jetzt abgleichen" (startet diese Aufgabe, mit UAC).
ABLAUF
  1. Lese-Zugang aus Zugang\lese-zugang.bin (verschluesselt, nur Administratoren/SYSTEM)
  2. NinjaOne lesen (wie Konsole: Geraete, Feld, Organisationen, Standorte)
  3. Geraete aktualisieren, Verlauf (1 Zeile pro PC und Tag), Updates (KB installiert/fehlgeschlagen)
  4. Aufraeumen: Verlauf/Abgleiche/Updates aelter als VerlaufTage, Audit aelter als AuditJahre (min. 5)
  5. Backup: Daten\Backup\PatchPilot_yyyy-MM-dd_HHmm.bak, aeltere als BackupTage loeschen
  6. Audit-Eintrag "Abgleich", neue Audit-Zeilen in Logs\Audit\Audit_yyyy-MM.txt, Kette pruefen
EXITCODES
  0 = ok, 3 = mit Fehlern (Details im Log Logs\Abgleich_yyyy-MM.log und Ereignisprotokoll), 5 = lief bereits
=====================================================================
#>
param([string]$Ausloeser = 'Aufgabe', [string]$Ordner = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Konsole-Daten.ps1')
. (Join-Path $PSScriptRoot 'Bericht-Daten.ps1')

$Prog = 'Abgleich ' + $script:PPBVersion
$LogDir = Join-Path $Ordner 'Logs'
function L([string]$Level, [string]$Text) { Write-PPBLog $LogDir 'Abgleich' $Level ('[Abgleich] ' + $Ausloeser + ' | ' + $Text) }

$mutex = New-Object Threading.Mutex($false, 'Global\PatchPilot_Bericht')
$got = $false; try { $got = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $got = $true }
if (-not $got) { L 'INFO' 'Abgleich laeuft bereits, dieser Start entfaellt.'; exit 5 }

$S = Read-PPBSettings $Ordner
$Conn = New-PPBConnString $S.SqlServer $S.Datenbank ('PatchPilot-' + $Prog)
$errs = New-Object Collections.ArrayList
$now = Get-Date; $now = $now.AddTicks(-($now.Ticks % [TimeSpan]::TicksPerSecond));  # volle Sekunden wie DATETIME2(0)
 $stamp = $now.ToString('yyyy-MM-dd HH:mm:ss')
$runId = $null; $count = 0

try {
    L '' 'Start'
    try { $runId = Invoke-PPBSql $Conn 'INSERT dbo.Abgleiche (Start, Ausloeser) VALUES (@s, @a); SELECT CAST(SCOPE_IDENTITY() AS BIGINT);' @{ s = $now; a = $Ausloeser } -Scalar }
    catch { throw ('Datenbank nicht erreichbar (' + $S.SqlServer + ', ' + $S.Datenbank + '): ' + $_.Exception.Message) }

    # ---- 1./2. NinjaOne lesen ----
    $z = Read-PPBSecret (Join-Path $Ordner 'Zugang\lese-zugang.bin')
    if (-not $z) { throw 'Kein Lese-Zugang gespeichert. Bericht-Einrichten.ps1 erneut ausfuehren.' }
    $acc = [pscustomobject]@{ Instance = [string]$z.inst; Cred = (New-Object Management.Automation.PSCredential([string]$z.cid, (ConvertTo-SecureString ([string]$z.sec) -AsPlainText -Force))) }
    try {
        $dev = Get-PPKDevices $acc
        $fld = Get-PPKFieldValues $acc
        $org = Get-PPKNames $acc 'organizations'; $loc = Get-PPKNames $acc 'locations'
    } catch { throw ('NinjaOne nicht lesbar: ' + (Get-PPKErrorText $_)) }
    $rows = @(Merge-PPKRows $dev $fld $org $loc $now)
    L '' ('Ziel NinjaOne | {0} Geraete gelesen, {1} Windows-PCs, {2} mit Feldinhalt' -f @($dev).Count, $rows.Count, $fld.Count)

    # ---- 3. Geraete, Verlauf, Updates ----
    $cols = $script:PPBColumns
    $setList = ($cols | ForEach-Object { "$_ = @$_" }) -join ', '
    $colList = $cols -join ', '; $parList = ($cols | ForEach-Object { "@$_" }) -join ', '
    $sqlDev = "UPDATE dbo.Geraete SET $setList, Abgleich = @Abgleich WHERE GeraetId = @GeraetId; IF @@ROWCOUNT = 0 INSERT dbo.Geraete (GeraetId, $colList, Abgleich) VALUES (@GeraetId, $parList, @Abgleich);"
    $sqlHis = "UPDATE dbo.Verlauf SET $setList, Abgleich = @Abgleich WHERE Tag = @Tag AND GeraetId = @GeraetId; IF @@ROWCOUNT = 0 INSERT dbo.Verlauf (Tag, GeraetId, $colList, Abgleich) VALUES (@Tag, @GeraetId, $parList, @Abgleich);"
    $failPc = 0
    foreach ($r in $rows) {
        try {
            $j = $fld[[long]$r.Id]
            $v = ConvertTo-PPBValues $r $j
            $p = @{ GeraetId = [long]$r.Id; Abgleich = $now; Tag = $now.Date }; foreach ($k in $v.Keys) { $p[$k] = $v[$k] }
            [void](Invoke-PPBSql $Conn $sqlDev $p -NonQuery)
            [void](Invoke-PPBSql $Conn $sqlHis $p -NonQuery)
            $keys = New-Object Collections.ArrayList
            if ($j) {
                foreach ($k in @($j.ok)) { if ($k) { [void]$keys.Add(@(([string]$k), 'installiert')) } }
                foreach ($k in @($j.fail)) { if ($k) { [void]$keys.Add(@(([string]$k), 'fehlgeschlagen')) } }
            }
            if ($keys.Count -gt 0) {
                $up = @{ g = [long]$r.Id; pc = $v.PC; t = $now }; $vals = @()
                for ($i = 0; $i -lt [math]::Min($keys.Count, 900); $i++) {
                    $kk = [string]$keys[$i][0]; if ($kk.Length -gt 80) { $kk = $kk.Substring(0, 80) }
                    $up["k$i"] = $kk; $up["s$i"] = $keys[$i][1]; $vals += "(@k$i, @s$i)"
                }
                $sqlUp = 'MERGE dbo.Updates AS t USING (SELECT DISTINCT Schluessel, Status FROM (VALUES ' + ($vals -join ', ') + ') AS x (Schluessel, Status)) AS v ' +
                    'ON t.GeraetId = @g AND t.Schluessel = v.Schluessel AND t.Status = v.Status ' +
                    'WHEN MATCHED THEN UPDATE SET ZuletztGesehen = @t, PC = @pc ' +
                    'WHEN NOT MATCHED THEN INSERT (GeraetId, PC, Schluessel, Status, ErstGesehen, ZuletztGesehen) VALUES (@g, @pc, v.Schluessel, v.Status, @t, @t);'
                [void](Invoke-PPBSql $Conn $sqlUp $up -NonQuery)
            }
            $count++
        } catch { $failPc++; if ($failPc -le 5) { [void]$errs.Add(('PC {0}: nicht geschrieben ({1})' -f $r.PC, $_.Exception.Message)) } }
    }
    if ($failPc -gt 5) { [void]$errs.Add(('{0} weitere PCs nicht geschrieben' -f ($failPc - 5))) }
    L '' ('Ziel Datenbank | {0} PCs geschrieben (Geraete, Verlauf, Updates)' -f $count)
    if ($count -gt 0 -and $failPc -eq 0) {
        $gone = Invoke-PPBSql $Conn 'DELETE dbo.Geraete WHERE Abgleich < @a; SELECT @@ROWCOUNT;' @{ a = $now } -Scalar
        if ([int]$gone -gt 0) { L '' ('Ziel Datenbank | {0} PCs nicht mehr in NinjaOne, aus Geraete entfernt (Verlauf bleibt)' -f $gone) }
    }

    # ---- 4. Aufraeumen ----
    try {
        $p = @{ d = [int]$S.VerlaufTage }
        $n1 = Invoke-PPBSql $Conn 'DELETE dbo.Verlauf WHERE Tag < DATEADD(DAY, -@d, CAST(SYSDATETIME() AS DATE)); SELECT @@ROWCOUNT;' $p -Scalar
        $n2 = Invoke-PPBSql $Conn 'DELETE dbo.Updates WHERE ZuletztGesehen < DATEADD(DAY, -@d, SYSDATETIME()); SELECT @@ROWCOUNT;' $p -Scalar
        [void](Invoke-PPBSql $Conn 'DELETE dbo.Abgleiche WHERE Start < DATEADD(DAY, -@d, SYSDATETIME());' $p -NonQuery)
        $n3 = Invoke-PPBSql $Conn 'EXEC dbo.AuditAufraeumen @Jahre = @j;' @{ j = [int]$S.AuditJahre } -Scalar
        if ([int]$n1 + [int]$n2 + [int]$n3 -gt 0) { L '' ('Ziel Aufraeumen | Verlauf {0}, Updates {1}, Audit {2} Zeilen geloescht (Aufbewahrung {3} Tage / Audit {4} Jahre)' -f $n1, $n2, $n3, $S.VerlaufTage, $S.AuditJahre) }
    } catch { [void]$errs.Add('Aufraeumen: ' + $_.Exception.Message) }

    # ---- 5. Backup ----
    try {
        $bdir = [string]$S.BackupOrdner; if (-not $bdir) { $bdir = Join-Path $Ordner 'Daten\Backup' }
        $bak = Join-Path $bdir ('{0}_{1}.bak' -f $S.Datenbank, $now.ToString('yyyy-MM-dd_HHmm'))
        [void](Invoke-PPBSql $Conn 'DECLARE @n NVARCHAR(128) = @db + N'' Backup''; BACKUP DATABASE @db TO DISK = @f WITH INIT, CHECKSUM, NAME = @n;' @{ db = [string]$S.Datenbank; f = $bak } -NonQuery -Timeout 900)
        $old = 0
        if (Test-Path -LiteralPath $bdir) {
            foreach ($f in @(Get-ChildItem -LiteralPath $bdir -Filter '*.bak' -File | Where-Object { $_.LastWriteTime -lt $now.AddDays(-[int]$S.BackupTage) })) { Remove-Item -LiteralPath $f.FullName -Force; $old++ }
        }
        L '' ('Ziel Backup | {0} geschrieben{1}' -f $bak, $(if ($old) { ", $old alte Backups (aelter als $($S.BackupTage) Tage) geloescht" } else { '' }))
        [void](Write-PPBEvent 210 'Information' ('Datenbank-Backup geschrieben: ' + $bak))
    } catch { [void]$errs.Add('Backup: ' + $_.Exception.Message) }
} catch {
    [void]$errs.Add($_.Exception.Message)
}

# ---- 6. Audit + Textdatei ----
$res = $(if ($errs.Count -eq 0) { 'ok' } else { 'mit Fehlern: ' + ($errs -join '; ') })
$auditOk = Write-PPBAudit $Conn '' 'Abgleich' ('Ausloeser ' + $Ausloeser + ', ' + $count + ' PCs') $res $Prog
try {
    $last = [long](Invoke-PPBSql $Conn "SELECT Wert FROM dbo.Einstellungen WHERE Name = N'AuditDateiBisId';" -Scalar)
    $new = @(Invoke-PPBSql $Conn 'SELECT Id, Zeit, Benutzer, VonPC, FuerPC, Aktion, Details, Ergebnis, Programm, Pruefsumme FROM dbo.Audit WHERE Id >= @a ORDER BY Id;' @{ a = [math]::Max(1, $last) })
    $chk = Test-PPBAuditChain $new
    $write = @($new | Where-Object { [long]$_.Id -gt $last })
    if ($write.Count -gt 0) {
        $adir = Join-Path $LogDir 'Audit'
        if (-not (Test-Path -LiteralPath $adir)) { [void](New-Item -ItemType Directory -Path $adir -Force) }
        foreach ($g in ($write | Group-Object { ([datetime]$_.Zeit).ToString('yyyy-MM') })) {
            $f = Join-Path $adir ('Audit_{0}.txt' -f $g.Name)
            if (-not (Test-Path -LiteralPath $f)) { Set-Content -LiteralPath $f -Value ('# Patch Pilot Audit-Protokoll ' + $g.Name + ' | Zeit | Benutzer | von PC | fuer PC | Aktion | Details | Ergebnis | Programm | Nr | Pruefsumme (Kette, siehe Bericht-Audit-Pruefen.ps1)') -Encoding UTF8 }
            Add-Content -LiteralPath $f -Value @($g.Group | ForEach-Object { Format-PPBAuditLine $_ }) -Encoding UTF8
        }
        [void](Invoke-PPBSql $Conn "UPDATE dbo.Einstellungen SET Wert = @w WHERE Name = N'AuditDateiBisId';" @{ w = [string]([long]$write[-1].Id) } -NonQuery)
        L '' ('Ziel Audit-Datei | {0} neue Zeilen in {1}' -f $write.Count, $adir)
    }
    if ($chk.Count -gt 0) {
        $t = 'Audit-Kette beschaedigt: ' + ($chk -join '; ')
        [void]$errs.Add($t); [void](Write-PPBEvent 301 'Error' $t); L 'FEHLER' $t
    }
    $keep = $now.AddYears(-[int]$S.AuditJahre)
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $LogDir 'Audit') -Filter 'Audit_*.txt' -File -ErrorAction SilentlyContinue)) {
        $m = [datetime]::MinValue
        if ([datetime]::TryParseExact(($f.BaseName -replace '^Audit_', ''), 'yyyy-MM', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$m) -and $m.AddMonths(1) -lt $keep) { Remove-Item -LiteralPath $f.FullName -Force }
    }
} catch { [void]$errs.Add('Audit-Datei: ' + $_.Exception.Message) }

# ---- Ende ----
$res = $(if ($errs.Count -eq 0) { 'ok' } else { 'mit Fehlern: ' + ($errs -join '; ') })
if ($runId) { try { [void](Invoke-PPBSql $Conn 'UPDATE dbo.Abgleiche SET Ende = SYSDATETIME(), Geraete = @n, Ergebnis = @e WHERE Id = @id;' @{ n = $count; e = $(if ($res.Length -gt 400) { $res.Substring(0, 400) } else { $res }); id = [long]$runId } -NonQuery) } catch { } }
if ($errs.Count -eq 0) {
    L '' ('Ende | ok, {0} PCs' -f $count)
    [void](Write-PPBEvent 200 'Information' ('Abgleich ok: ' + $count + ' PCs (' + $Ausloeser + ')'))
    $code = 0
} else {
    foreach ($e in $errs) { L 'FEHLER' $e }
    L '' ('Ende | mit Fehlern, {0} PCs' -f $count)
    [void](Write-PPBEvent 201 'Error' ('Abgleich mit Fehlern (' + $Ausloeser + '): ' + ($errs -join '; ')))
    $code = 3
}
try { $mutex.ReleaseMutex() } catch { }
exit $code
