# Tests Patch Pilot Konsole 0.3.0 (Cloud pwsh7; Fenster selbst nur Syntax/XAML, WPF gibt es nur unter Windows)
param([string]$Src = (Join-Path (Split-Path -Parent $PSScriptRoot) 'quellen'))
$ok = 0; $bad = 0
function T([string]$n, [bool]$c, [string]$i = '') { if ($c) { $script:ok++; "OK   $n" } else { $script:bad++; "FEHL $n $i" } }
$kd = Join-Path $Src 'PatchPilot-Konsole'
$files = @((Join-Path $kd 'Konsole-Daten.ps1'), (Join-Path $kd 'PatchPilot-Konsole.ps1'), (Join-Path $Src 'Notaus-PatchPilot-NinjaOne_V1.0.ps1'), (Join-Path $kd 'Konsole-Aktion.ps1'), (Join-Path $kd 'Bericht-Daten.ps1'))
foreach ($f in $files) {
    $e = $null; [void][Management.Automation.Language.Parser]::ParseFile($f, [ref]$null, [ref]$e)
    T "Syntax $(Split-Path -Leaf $f)" ($e.Count -eq 0)
    $b = [IO.File]::ReadAllBytes($f)
    T "ASCII ohne BOM $(Split-Path -Leaf $f)" (-not ($b | Where-Object { $_ -gt 127 }))
}
$txt = Get-Content -Raw $files[1]
$xs = [regex]::Matches($txt, "(?s)@'\r?\n(<Window.*?</Window>)\r?\n'@")
T 'zwei XAML-Bloecke (Zugang, Hauptfenster)' ($xs.Count -eq 2)
foreach ($m in $xs) { $okx = $true; try { [xml]$m.Groups[1].Value | Out-Null } catch { $okx = $false }; T 'XAML wohlgeformt' $okx }
T 'Notaus-Knopf im Fenster und verdrahtet' ($txt -match 'Name="Notaus"' -and $txt -match '\$ui\.Notaus\.Add_Click\(\{ Invoke-PPKNotaus \}\)')
T 'Notaus: Rueckfrage Ja/Nein vor dem Start' ($txt -match "'YesNo', 'Warning'\) -ne 'Yes'")
T 'Notaus: PC aus -> nicht starten' ($txt -match '(?s)if \(\$r\.Offline\) \{.*?return')
T 'Aktionen nur mit UAC (Start-Process -Verb RunAs, Konsole-Aktion.ps1)' ($txt -match "Start-Process powershell\.exe -ArgumentList \`$a -Verb RunAs -PassThru -Wait" -and $txt -match "Konsole-Aktion\.ps1")
T 'Knoepfe Jetzt abgleichen und Notaus-Anmeldung neu verdrahtet' ($txt -match 'Name="Sync"' -and $txt -match 'Name="Login"' -and $txt -match '\$ui\.Sync\.Add_Click\(\{ Invoke-PPKSync \}\)' -and $txt -match '\$ui\.Login\.Add_Click\(\{ Invoke-PPKLoginNew \}\)')
foreach ($w in 'Konsole gestartet', 'Konsole beendet', 'CSV-Export', 'Lese-Zugang geaendert', 'Feldnamen pruefen', 'abgebrochen: UAC abgelehnt', 'nicht gestartet: PC laut NinjaOne aus') { T "Audit: $w" ($txt -match [regex]::Escape("'$w'")) }
T 'kein Aktionsprotokoll mehr nur auf dem PC (aktionen.log)' ($txt -notmatch 'Write-PPKAction')
$ka = Get-Content -Raw $files[3]
T 'Konsole-Aktion: ohne Adminrechte Exit 10' ($ka -match "exit 10")
T 'Konsole-Aktion: gleiche Anmeldedatei wie Test V2.1' ($ka -match "anmeldung-notaus\.bin" -and $ka -match "http://localhost:9090/" -and $ka -match "monitoring management offline_access")
T 'Konsole-Aktion: PC-Name muss zur Geraete-ID passen' ($ka -match 'PC-Name passt nicht')

# Datenteil
$env:APPDATA = Join-Path ([IO.Path]::GetTempPath()) ('ppk03-' + [guid]::NewGuid().ToString('N'))
. $files[0]
. $files[4]
T 'Version 0.3.0' ($script:PPKVersion -eq '0.3.0')
T 'Audit-Verbindung Standard .\SQLEXPRESS / PatchPilot, Windows-Anmeldung' ((Get-PPKAuditConn) -match 'Data Source=\.\\SQLEXPRESS' -and (Get-PPKAuditConn) -match 'Initial Catalog=PatchPilot' -and (Get-PPKAuditConn) -match 'Integrated Security=True')
T 'nur ein Feld: updateStatusQuoData' ($script:PPKField -eq 'updateStatusQuoData')
$now = Get-Date '2026-11-24 18:00'
$raw = [pscustomobject]@{ id = 7; systemName = 'PC-1'; nodeClass = 'WINDOWS_WORKSTATION'; organizationId = 1; locationId = 2; offline = $false; lastContact = 0; lastLoggedInUser = 'DOM\max'; ipAddresses = @('10.0.0.5'); os = [pscustomobject]@{ name = 'Windows 11'; buildNumber = '26200'; releaseId = '25H2' } }
$sd = Select-PPKDevice $raw
T 'Benutzer/IP verworfen' (-not ($sd.PSObject.Properties.Name -match 'User|ip'))

# Feldinhalt wie von Patch Pilot 0.20.2 (Vorsatz = verstuemmeltes BOM)
$ppJson = '{"v":"PP0.20.2","ts":"2026-11-24T16:00:00Z","mf":"Dell Inc.","md":"Latitude 5440","wv":"25H2","wb":"26200.9168","ws":"STICHTAG_ERREICHT","rp":false,"wsu":true,"ok":[],"fail":[],"pp":{"v":"0.20.2","t":"2026-11-24 17:00","src":"Aufgabe PatchPilot-Friday","ec":"0 = ok","lr":"2026-11-24 16:58","res":"Updates installiert: 3","ad":0,"nx":"2026-11-27","rbp":false,"sw":"D1 F1 T1","fu":{"sw":"an"}}}'
$j = ConvertFrom-PPKFieldText ([string][char]0xEF + [char]0xBB + [char]0xBF + $ppJson)
T 'Feld mit Vorsatz lesbar' ($null -ne $j -and $j.pp.v -eq '0.20.2')
T 'kaputtes Feld -> leer (Grau)' ($null -eq (ConvertFrom-PPKFieldText 'kein json'))
T 'Gruen' ((Get-PPKStatus $j $now)[0] -eq 'Gruen') ((Get-PPKStatus $j $now)[1])
$j2 = $ppJson | ConvertFrom-Json; $j2.pp.ad = 5
T 'Rot ab 5 Fehltagen' ((Get-PPKStatus $j2 $now)[0] -eq 'Rot')
$j3 = $ppJson | ConvertFrom-Json; $j3.pp | Add-Member it ([pscustomobject]@{ '1004' = 2 })
T 'Rot bei IT-Meldung 1004 (WSUS umgangen)' ((Get-PPKStatus $j3 $now)[1] -like '*1004 = WSUS umgangen*')
$j4 = $ppJson | ConvertFrom-Json; $j4.pp | Add-Member na '2026-11-24 10:00'
T 'Gelb nach Notaus' ((Get-PPKStatus $j4 $now)[0] -eq 'Gelb' -and (Get-PPKStatus $j4 $now)[1] -like '*Notaus am 24.11.*')
$j5 = $ppJson | ConvertFrom-Json; $j5.pp.t = '2026-11-10 10:00'
T 'Gelb Meldung veraltet' ((Get-PPKStatus $j5 $now)[1] -like '*veraltet (14 T.)*')
$j6 = $ppJson | ConvertFrom-Json; $j6.pp.fu | Add-Member hold @('26H2: 12345678 Treiber')
T 'Gelb Safeguard Hold' ((Get-PPKStatus $j6 $now)[1] -like '*zurueckgehalten*')
$j7 = $ppJson | ConvertFrom-Json; $j7.pp | Add-Member err @('24.11. 12:00 F Ablauf: Download fehlgeschlagen')
T 'Gelb Fehler im Log' ((Get-PPKStatus $j7 $now)[1] -like '*Fehler im Log*')
$col = '{"v":"1.4.15","ts":"2026-11-23T10:00:00Z","mf":"Dell Inc.","md":"Latitude 5440","wv":"25H2","wb":"26200.9000","ws":"UNTER_STICHTAG","rp":true}' | ConvertFrom-Json
$sc = Get-PPKStatus $col $now
T 'Grau bei nur Collector-Daten, mit Hinweisen' ($sc[0] -eq 'Grau' -and $sc[1] -like '*vor 0.20.2*' -and $sc[1] -like '*Neustart*' -and $sc[1] -like '*Stichtag*') ($sc -join ' | ')
T 'Grau ohne Meldung' ((Get-PPKStatus $null $now)[0] -eq 'Grau')
T 'Meldezeit Collector (UTC) umgerechnet' ((Get-PPKReportTime $col) -eq ([datetime]'2026-11-23 10:00:00Z').ToLocalTime())

# Zeilen + Abgleich baugleicher PCs
$d2 = Select-PPKDevice ([pscustomobject]@{ id = 8; systemName = 'PC-2'; nodeClass = 'WINDOWS_WORKSTATION'; organizationId = 1; locationId = 2; offline = $true; lastContact = ([DateTimeOffset](Get-Date '2026-11-20 08:00')).ToUnixTimeSeconds() })
$d3 = Select-PPKDevice ([pscustomobject]@{ id = 9; systemName = 'PC-3'; nodeClass = 'WINDOWS_WORKSTATION'; organizationId = 1; locationId = 2; offline = $false })
$srv = Select-PPKDevice ([pscustomobject]@{ id = 10; systemName = 'SRV'; nodeClass = 'WINDOWS_SERVER'; organizationId = 1; locationId = 2 })
$j8 = $ppJson | ConvertFrom-Json; $j8.wb = '26200.9168'
$rows = Merge-PPKRows @($sd, $d2, $d3, $srv) @{ [long]7 = $j; [long]8 = $col; [long]9 = $j8 } @{ [long]1 = 'Firma' } @{ [long]2 = 'Mobiles Arbeiten' } $now
T 'Server ausgeblendet' (@($rows).Count -eq 3)
$r1 = $rows | Where-Object PC -eq 'PC-1'; $r2 = $rows | Where-Object PC -eq 'PC-2'
T 'Spalten aus pp-Block' ($r1.PatchPilot -eq '0.20.2' -and $r1.NaechsterLauf -eq '2026-11-27' -and $r1.Schalter -eq 'D1 F1 T1' -and $r1.Neustart -eq 'nein') ("$($r1.PatchPilot) $($r1.NaechsterLauf) $($r1.Neustart)")
T 'Windows aus Feld' ($r1.Windows -eq '25H2 26200.9168')
T 'Neustart (Windows) aus Collector-Daten' ($r2.Neustart -eq 'ja (Windows)')
T 'Baugleich: PC-2 unter bestem Stand' ($r2.Baugleich -like 'unter baugleichen: bester Stand 26200.9168 (2 von 3 PCs)') $r2.Baugleich
T 'Baugleich: PC-1 aktuellster Stand' ($r1.Baugleich -like 'aktuellster Stand (3 PCs*') $r1.Baugleich
T 'Detail mit Ergebnis und Windows-Zeile' ($r1.Detail -match 'Updates installiert: 3' -and $r1.Detail -match 'Windows 25H2 26200\.9168')
T 'Detail Collector-Hinweis' ($r2.Detail -match 'erst ab 0\.20\.2')
T 'Offline-Merker fuer Notaus' ($r2.Offline -eq $true -and $r1.Offline -eq $false)
T 'Zusammenfassung' ((Get-PPKSummary $rows) -like '3 PCs*Patch Pilot: 0.20.2: 2')
$csv = Join-Path $env:APPDATA 't.csv'; New-Item -ItemType Directory -Force (Split-Path $csv) | Out-Null
Export-PPKCsv $rows $csv
$c = Get-Content $csv -Raw
T 'CSV mit Baugleich, ohne Detail' ($c -match 'Baugleich' -and $c -notmatch '"Detail"' -and $c -match 'PC-2')

# Notaus: Aufruf und Anmeldung (Teile ohne Netz)
$body = New-PPKScriptBody 123 | ConvertFrom-Json
T 'Notaus-Body wie Modul: type SCRIPT, id, runAs system' ($body.type -eq 'SCRIPT' -and $body.id -eq 123 -and $body.runAs -eq 'system')
$na = Get-Content -Raw $files[2]
T 'Notaus-Skript: nur ab 0.10.24 / 0.20.2, sonst Code 5' ($na -match "Build -ge 24" -and $na -match "\[version\]'0\.20\.2'" -and $na -match 'exit 5')
T 'Notaus-Skript: meldet Stand danach (Update-Status)' ($na -match "Update-Status\.ps1")

# Versionspruefung des Notaus-Skripts (Logik aus dem Skript, gleiche Regel)
function Test-V([string]$t) { $ver = [version]$t; $okVer = $false
    if ($ver.Major -eq 0 -and $ver.Minor -eq 10 -and $ver.Build -ge 24) { $okVer = $true }
    if ($ver.Major -eq 0 -and $ver.Minor -ge 20 -and $ver -ge [version]'0.20.2') { $okVer = $true }
    if ($ver.Major -ge 1) { $okVer = $true }; return $okVer }
T 'Regel im Skript unveraendert' ($na -match [regex]::Escape("if (`$ver.Major -eq 0 -and `$ver.Minor -eq 10 -and `$ver.Build -ge 24) { `$okVer = `$true }"))
T 'Version 0.10.23 abgelehnt, 0.10.24 ok' (-not (Test-V '0.10.23') -and (Test-V '0.10.24'))
T 'Version 0.20.1 abgelehnt, 0.20.2/0.20.10 ok' (-not (Test-V '0.20.1') -and (Test-V '0.20.2') -and (Test-V '0.20.10'))

# Seitenweise lesen (API gespielt)
$script:calls = @()
function Invoke-PPKGet($Access, [string]$Path, [hashtable]$Query) {
    $script:calls += "$Path"
    if ($Path -eq 'queries/custom-fields') {
        $pg = 0; if ($Query.cursor) { $pg = [int]$Query.cursor }
        $n = $(if ($pg -lt 1) { 1000 } else { 5 })
        return [pscustomobject]@{ cursor = [pscustomobject]@{ name = [string]($pg + 1) }; results = @(for ($i = 0; $i -lt $n; $i++) { [pscustomobject]@{ deviceId = $pg * 1000 + $i + 1; fields = [pscustomobject]@{ updateStatusQuoData = $ppJson; fremd = 'x' } } }) }
    }
}
$fv = Get-PPKFieldValues $null
T 'Feld 2 Seiten, 1005 Geraete' ($fv.Count -eq 1005 -and $fv[[long]1].pp.v -eq '0.20.2')
Remove-Item -LiteralPath $env:APPDATA -Recurse -Force -ErrorAction SilentlyContinue
"`nErgebnis: $ok OK, $bad FEHLER"
