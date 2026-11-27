#requires -Version 5.1
<#
=====================================================================
Konsole-Daten  (Patch Pilot Konsole 0.3.0, lesen + Notaus + Audit)
=====================================================================
ZWECK
  Datenteil der Konsole: Zugang speichern, NinjaOne-API lesen, Zeilen zusammenfuegen,
  Ampel berechnen, CSV schreiben. Kein Fenster-Code (der steckt in PatchPilot-Konsole.ps1).

NINJAONE-API (nur lesen, Scope "monitoring")
  Token:   POST https://<Instanz>/ws/oauth/token  (grant_type=client_credentials, scope=monitoring)
  Geraete: GET  /v2/devices-detailed   (Seiten: pageSize + after = letzte Geraete-ID)
  Feld:    GET  /v2/queries/custom-fields?fields=updateStatusQuoData   (Seiten: cursor)
           Ab 0.2.0 (Buddy 24.11.: 0 neue Felder) nur noch dieses eine vorhandene Feld. Es schreibt
           Patch Pilot ab 0.20.2 selbst (Block pp), aeltere PCs der Collector (Update_StatusQuo_1).
           Vor dem JSON kann ein verstuemmeltes BOM stehen: gelesen wird ab der ersten "{".
  Namen:   GET  /v2/organizations, /v2/locations
  Pfade wie im bewaehrten PowerShell-Modul "NinjaOne" (PowerShell Gallery). Antwortet die Instanz
  mit 404, wird automatisch /api/v2/... versucht.

DATENSCHUTZ
  Die API liefert auch angemeldete Benutzer und IP-Adressen. Diese Felder werden sofort
  verworfen (nur die unten genannten Felder werden uebernommen), nie angezeigt, nie gespeichert.
  Zugang (Client-Secret) liegt verschluesselt (Windows-DPAPI, nur dieses Windows-Konto auf diesem PC)
  in %APPDATA%\PatchPilot-Konsole\zugang.xml.
=====================================================================
#>
$script:PPKVersion = '0.3.0'
$script:PPKField = 'updateStatusQuoData'   # ab 0.2.0: einziges Feld (vorhanden, kein neues)
$script:PPKStaleDays = 8      # wie Statusliste (Update_StatusQuo): "veraltet" ab mehr als 8 Tagen
$script:PPKFailRed = 5        # wie Patch Pilot: IT-Hinweis ab 5 Fehltagen
$script:PPKDir = Join-Path $(if ($env:APPDATA) { $env:APPDATA } else { [IO.Path]::GetTempPath() }) 'PatchPilot-Konsole'   # ab 0.3.0: auch ohne APPDATA (z. B. Dienstkonto)
$script:PPKToken = $null; $script:PPKTokenEnd = [datetime]::MinValue; $script:PPKApi = 'v2'

# ---------------- Zugang ----------------
function Save-PPKAccess([string]$Instance, [string]$ClientId, [Security.SecureString]$Secret) {
    if (-not (Test-Path -LiteralPath $script:PPKDir)) { New-Item -ItemType Directory -Path $script:PPKDir -Force | Out-Null }
    $o = [pscustomobject]@{ Instance = (ConvertTo-PPKInstance $Instance); Cred = (New-Object Management.Automation.PSCredential($ClientId.Trim(), $Secret)) }
    $o | Export-Clixml -LiteralPath (Join-Path $script:PPKDir 'zugang.xml')   # SecureString -> DPAPI (Benutzer + PC)
    $script:PPKToken = $null
}
function Read-PPKAccess {
    $f = Join-Path $script:PPKDir 'zugang.xml'
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    try { return (Import-Clixml -LiteralPath $f) } catch { return $null }
}
function ConvertTo-PPKInstance([string]$t) {
    $t = ([string]$t).Trim() -replace '^(?i)https?://', ''
    return ($t -split '/')[0]
}

# ---------------- Fehlertexte ----------------
function Get-PPKHttpText([int]$Code) {
    switch ($Code) {
        400 { return '400 = Anfrage ungueltig (Zugangsdaten oder Instanz pruefen)' }
        401 { return '401 = nicht angemeldet (Client-ID/Secret falsch oder abgelaufen)' }
        403 { return '403 = keine Berechtigung (API-Zugang braucht Scope "Monitoring")' }
        404 { return '404 = Adresse nicht gefunden (Instanz pruefen, z. B. eu.ninjarmm.com)' }
        429 { return '429 = zu viele Anfragen, bitte 1 Minute warten' }
        default { if ($Code -ge 500) { return "$Code = Stoerung bei NinjaOne, spaeter erneut versuchen" }; return "$Code = unbekannter Fehler" }
    }
}
function Get-PPKErrorText($Err) {
    $code = 0
    try { $code = [int]$Err.Exception.Response.StatusCode } catch { $code = 0 }
    if ($code -gt 0) {
        # Ab 0.3.0: Grund aus der Antwort von NinjaOne anhaengen (OAuth: error / error_description, nie Geheimnisse)
        $why = ''
        try { $j = [string]$Err.ErrorDetails.Message | ConvertFrom-Json; $why = (@([string]$j.error, [string]$j.error_description, [string]$j.message) | Where-Object { $_ }) -join ': ' } catch { $why = '' }
        if ($why.Length -gt 200) { $why = $why.Substring(0, 200) }
        return ((Get-PPKHttpText $code) + $(if ($why) { ' [NinjaOne: ' + $why + ']' } else { '' }))
    }
    $m = [string]$Err.Exception.Message
    if ($m -match '(?i)remote name could not be resolved|No such host|Name or service not known') { return 'Instanz nicht erreichbar (Adresse falsch oder kein Internet)' }
    return ('Verbindung fehlgeschlagen: ' + $m)
}

# ---------------- API ----------------
function Get-PPKToken($Access) {
    if ($script:PPKToken -and (Get-Date) -lt $script:PPKTokenEnd) { return $script:PPKToken }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    # Ab 0.3.0: Formular selbst kodieren (gleich in PowerShell 5.1 und 7), Leerzeichen/Zeilenumbrueche vom Einfuegen entfernen
    $enc = { param($t) [uri]::EscapeDataString(([string]$t).Trim()) }
    $body = 'grant_type=client_credentials&client_id=' + (& $enc $Access.Cred.UserName) + '&client_secret=' + (& $enc $Access.Cred.GetNetworkCredential().Password) + '&scope=monitoring'
    $r = Invoke-RestMethod -Method Post -Uri ("https://{0}/ws/oauth/token" -f $Access.Instance) -Body $body -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -TimeoutSec 30
    $script:PPKToken = [string]$r.access_token
    $sec = 3000; if ($r.expires_in) { $sec = [int]$r.expires_in - 60 }
    $script:PPKTokenEnd = (Get-Date).AddSeconds([math]::Max(60, $sec))
    return $script:PPKToken
}
function Invoke-PPKGet($Access, [string]$Path, [hashtable]$Query) {
    $tok = Get-PPKToken $Access
    $qs = ''
    if ($Query -and $Query.Count -gt 0) { $qs = '?' + (($Query.GetEnumerator() | ForEach-Object { $_.Key + '=' + [uri]::EscapeDataString([string]$_.Value) }) -join '&') }
    $h = @{ Authorization = "Bearer $tok"; Accept = 'application/json' }
    # Ab 0.3.0: Antwort erst in eine Variable. PowerShell 5.1 gibt ein JSON-Array von Invoke-RestMethod als EIN
    # Objekt weiter; "return $r" gibt die Eintraege einzeln zurueck (sonst waere @(...) beim Aufrufer verschachtelt).
    $r = $null
    try {
        $r = Invoke-RestMethod -Method Get -Uri ("https://{0}/{1}/{2}{3}" -f $Access.Instance, $script:PPKApi, $Path, $qs) -Headers $h -UseBasicParsing
    } catch {
        $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch { }
        if ($code -eq 404 -and $script:PPKApi -eq 'v2') {
            $script:PPKApi = 'api/v2'
            $r = Invoke-RestMethod -Method Get -Uri ("https://{0}/{1}/{2}{3}" -f $Access.Instance, $script:PPKApi, $Path, $qs) -Headers $h -UseBasicParsing
        } else { throw }
    }
    return $r
}
function Get-PPKDevices($Access) {
    $all = New-Object Collections.ArrayList
    $after = 0; $size = 500
    do {
        $q = @{ pageSize = $size }; if ($after -gt 0) { $q.after = $after }
        $page = @(Invoke-PPKGet $Access 'devices-detailed' $q)
        foreach ($d in $page) { [void]$all.Add((Select-PPKDevice $d)) }
        if ($page.Count -gt 0) { $after = [long]$page[-1].id }
    } while ($page.Count -eq $size)
    return $all.ToArray()
}
# Nur diese Felder werden uebernommen. Benutzer, IP-Adressen usw. werden hier verworfen.
function Select-PPKDevice($d) {
    $os = $d.os
    $name = [string]$d.systemName; if (-not $name) { $name = [string]$d.displayName }
    [pscustomobject]@{
        Id = [long]$d.id; Name = $name; Class = [string]$d.nodeClass
        OrgId = [long]$d.organizationId; LocId = [long]$d.locationId
        Offline = [bool]$d.offline; LastContact = [double]('0' + [string]$d.lastContact)
        OsName = [string]$os.name; OsBuild = [string]$os.buildNumber; OsRelease = [string]$os.releaseId
    }
}
function Get-PPKFieldValues($Access) {
    $map = @{}
    $cursor = ''; $size = 1000; $guard = 0
    do {
        $q = @{ fields = $script:PPKField; pageSize = $size }
        if ($cursor) { $q.cursor = $cursor }
        $r = Invoke-PPKGet $Access 'queries/custom-fields' $q
        $res = @(); if ($null -ne $r.results) { $res = @($r.results) } else { $res = @($r) }
        foreach ($x in $res) {
            if ($null -eq $x.deviceId -or -not $x.fields) { continue }
            $p = $x.fields.PSObject.Properties[$script:PPKField]
            if ($null -eq $p) { continue }
            $j = ConvertFrom-PPKFieldText ([string]$p.Value)
            if ($null -ne $j) { $map[[long]$x.deviceId] = $j }
        }
        $cursor = ''; if ($r.cursor -and $r.cursor.name) { $cursor = [string]$r.cursor.name }
        $guard++
    } while ($cursor -and $res.Count -eq $size -and $guard -lt 100)
    return $map
}
# Feldinhalt -> Objekt. Vorsatz (verstuemmeltes BOM) vor der ersten "{" wird abgeschnitten. Unlesbar: $null.
function ConvertFrom-PPKFieldText([string]$Text) {
    if (-not $Text) { return $null }
    $i = $Text.IndexOf('{'); if ($i -lt 0) { return $null }
    try { return ($Text.Substring($i) | ConvertFrom-Json) } catch { return $null }
}
function Get-PPKNames($Access, [string]$Path) {
    $m = @{}
    foreach ($x in @(Invoke-PPKGet $Access $Path @{})) { if ($null -ne $x.id) { $m[[long]$x.id] = [string]$x.name } }
    return $m
}

# ---------------- Zeilen bauen ----------------
function Get-PPKProp($o, [string]$n) {
    if ($null -eq $o) { return $null }
    $p = $o.PSObject.Properties[$n]; if ($null -eq $p) { return $null }
    return $p.Value
}
function Get-PPKText($o, [string]$n) { $v = Get-PPKProp $o $n; if ($null -eq $v) { return '' }; return ([string]$v).Trim() }
function ConvertTo-PPKDate([string]$t) {
    $d = [datetime]::MinValue
    if ([datetime]::TryParseExact($t, 'yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d }
    return $null
}
# Zeitpunkt der Meldung: pp.t (Ortszeit) oder ts (UTC, Collector)
function Get-PPKReportTime($j) {
    $pp = Get-PPKProp $j 'pp'
    $t = ConvertTo-PPKDate (Get-PPKText $pp 't'); if ($t) { return $t }
    $raw = Get-PPKProp $j 'ts'
    if ($raw -is [datetime]) { return $raw.ToLocalTime() }   # PowerShell 7 wandelt ISO-Zeiten beim Einlesen selbst um
    $ts = Get-PPKText $j 'ts'; $d = [datetime]::MinValue
    if ([datetime]::TryParseExact($ts, 'yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture, ([Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal), [ref]$d)) { return $d.ToLocalTime() }
    return $null
}
function Get-PPKOnlineText($dev, [datetime]$Now) {
    if (-not $dev.Offline) { return 'online' }
    if ($dev.LastContact -le 0) { return 'aus' }
    $lc = [DateTimeOffset]::FromUnixTimeSeconds([long]$dev.LastContact).LocalDateTime
    $days = [int][math]::Floor(($Now - $lc).TotalDays)
    return ('aus seit {0} ({1} T.)' -f $lc.ToString('dd.MM.'), $days)
}
# IT-Meldungen von Patch Pilot, die sofort Rot bedeuten (Ereignis-ID: Klartext)
$script:PPKRedEvents = @{ '1000' = 'Patch Pilot startet nicht'; '1001' = 'keine Updates geladen'; '1003' = 'lange kein erfolgreicher Updatelauf'; '1004' = 'WSUS umgangen' }
# Ampel aus dem Feld. Rueckgabe: @(Farbe, Grund)
function Get-PPKStatus($j, [datetime]$Now) {
    if ($null -eq $j) { return @('Grau', 'keine Meldung im Feld updateStatusQuoData') }
    $pp = Get-PPKProp $j 'pp'
    $red = @(); $yel = @()
    $mz = Get-PPKReportTime $j
    if ($mz -and ($Now - $mz).TotalDays -gt $script:PPKStaleDays) { $yel += ('Meldung veraltet ({0} T.)' -f [int][math]::Floor(($Now - $mz).TotalDays)) }
    if ([string](Get-PPKProp $j 'rp') -eq 'True') { $yel += 'Windows verlangt Neustart' }
    if ((Get-PPKText $j 'ws') -eq 'UNTER_STICHTAG') { $yel += 'Windows unter Stichtag' }
    if ($null -eq $pp) {
        $g = @('nur Collector-Daten, Patch Pilot meldet noch nicht (vor 0.20.2)') + $yel
        return @('Grau', ($g -join ', '))
    }
    $ad = 0; [void][int]::TryParse((Get-PPKText $pp 'ad'), [ref]$ad)
    if ($ad -ge $script:PPKFailRed) { $red += "$ad Fehltage" } elseif ($ad -gt 0) { $yel += "$ad Fehltage" }
    $it = Get-PPKProp $pp 'it'
    if ($it) { foreach ($p in $it.PSObject.Properties) { if ($script:PPKRedEvents.ContainsKey($p.Name)) { $red += ('IT-Meldung ' + $p.Name + ' = ' + $script:PPKRedEvents[$p.Name]) } else { $yel += ('IT-Meldung ' + $p.Name) } } }
    if ([string](Get-PPKProp $pp 'rbp') -eq 'True') { $yel += 'Neustart von Patch Pilot vorgemerkt' }
    $na = ConvertTo-PPKDate (Get-PPKText $pp 'na')
    if ($na -and ($Now - $na).TotalDays -le $script:PPKStaleDays) { $yel += ('Notaus am ' + $na.ToString('dd.MM.')) }
    $fu = Get-PPKProp $pp 'fu'
    if ($fu -and (Get-PPKProp $fu 'hold')) { $yel += 'Funktionsupdate von Microsoft zurueckgehalten' }
    $cx = Get-PPKProp $pp 'cx'
    if ($cx -and ((Get-PPKProp $cx 'rep') -or (Get-PPKProp $cx 'f'))) { $yel += 'Citrix-Problem' }
    if (@(Get-PPKProp $pp 'err' | Where-Object { [string]$_ -match '^\d\d\.\d\d\. \d\d:\d\d F ' }).Count -gt 0) { $yel += 'Fehler im Log' }
    if ($red.Count -gt 0) { return @('Rot', (($red + $yel) -join ', ')) }
    if ($yel.Count -gt 0) { return @('Gelb', ($yel -join ', ')) }
    return @('Gruen', 'ok')
}
# Windows-Stand "Build.UBR" vergleichbar machen (26200.9168 -> [version] 26200.9168)
function ConvertTo-PPKBuild([string]$t) { try { if ($t -match '^\d+\.\d+$') { return [version]$t } } catch { }; return $null }
# Abgleich baugleicher PCs (Buddy 24.11.): gleicher Hersteller + Modell. Liegt ein PC unter dem besten Stand
# seiner Gruppe (mindestens 2 PCs mit Stand), steht das in der Spalte "Baugleich". Nur Hinweis, keine Ampel.
function Set-PPKCompare($Rows) {
    $groups = @{}
    foreach ($r in @($Rows)) { if ($r.Modell -and $r.Build) { $k = $r.Hersteller + '|' + $r.Modell; if (-not $groups.ContainsKey($k)) { $groups[$k] = New-Object Collections.ArrayList }; [void]$groups[$k].Add($r) } }
    foreach ($k in $groups.Keys) {
        $g = @($groups[$k]); if ($g.Count -lt 2) { continue }
        $best = $g | Sort-Object { $_.Build } -Descending | Select-Object -First 1
        $same = @($g | Where-Object { $_.Build -eq $best.Build }).Count
        foreach ($r in $g) {
            if ($r.Build -lt $best.Build) { $r.Baugleich = ('unter baugleichen: bester Stand {0} ({1} von {2} PCs)' -f $best.Build, $same, $g.Count) }
            else { $r.Baugleich = ('aktuellster Stand ({0} PCs gleiches Modell)' -f $g.Count) }
        }
    }
}
function Get-PPKDetail($j) {
    if ($null -eq $j) { return 'Keine Meldung im Feld updateStatusQuoData.' }
    $pp = Get-PPKProp $j 'pp'
    $l = New-Object Collections.ArrayList
    if ($pp) {
        [void]$l.Add(('Patch Pilot {0} | Meldung {1} | Ausloeser {2} | Exitcode {3}' -f (Get-PPKText $pp 'v'), (Get-PPKText $pp 't'), (Get-PPKText $pp 'src'), (Get-PPKText $pp 'ec')))
        [void]$l.Add(('Letzter Lauf {0}: {1}' -f (Get-PPKText $pp 'lr'), (Get-PPKText $pp 'res')))
        [void]$l.Add(('Letzter erfolgreicher Lauf {0} | naechster Lauf {1} | Schalter {2} | frei auf C: {3} GB | PC-Start vor {4} Tagen' -f (Get-PPKText $pp 'lok'), (Get-PPKText $pp 'nx'), (Get-PPKText $pp 'sw'), (Get-PPKText $pp 'dk'), (Get-PPKText $pp 'up')))
        $fu = Get-PPKProp $pp 'fu'
        if ($fu) { $h = @(Get-PPKProp $fu 'hold'); [void]$l.Add(('Funktionsupdates {0}{1}' -f (Get-PPKText $fu 'sw'), $(if ($h.Count -gt 0 -and $h[0]) { ' | von Microsoft zurueckgehalten: ' + ($h -join '; ') } else { '' }))) }
        $cx = Get-PPKProp $pp 'cx'
        if ($cx) { [void]$l.Add(('Citrix: installiert {0}, neueste {1}, Freigabe {2}{3}' -f (Get-PPKText $cx 'iv'), (Get-PPKText $cx 'lv'), (Get-PPKText $cx 'fr'), $(if (Get-PPKText $cx 'lr') { ', zuletzt: ' + (Get-PPKText $cx 'lr') } else { '' }))) }
        $sf = @(Get-PPKProp $pp 'sf'); if ($sf.Count -gt 0 -and $sf[0]) { [void]$l.Add(''); [void]$l.Add('Sonderfaelle:'); foreach ($x in $sf) { [void]$l.Add('  - ' + $x) } }
        $er = @(Get-PPKProp $pp 'err'); if ($er.Count -gt 0 -and $er[0]) { [void]$l.Add(''); [void]$l.Add('Fehlerlog (14 Tage, F = Fehler, W = Warnung):'); foreach ($x in $er) { [void]$l.Add('  ' + $x) } }
    } else {
        [void]$l.Add('Patch Pilot meldet noch nicht selbst (erst ab 0.20.2). Angezeigt werden die Collector-Daten.')
    }
    [void]$l.Add('')
    [void]$l.Add(('Windows {0} {1} ({2}) | Neustart noetig: {3} | BIOS {4} ({5}) | Updates seit Freitag ok: {6}' -f (Get-PPKText $j 'wv'), (Get-PPKText $j 'wb'), (Get-PPKText $j 'ws'), (Get-PPKText $j 'rp'), (Get-PPKText $j 'bv'), (Get-PPKText $j 'bd'), (Get-PPKText $j 'wsu')))
    return ($l -join "`r`n")
}
function Merge-PPKRows($Devices, [hashtable]$Fields, [hashtable]$Orgs, [hashtable]$Locs, [datetime]$Now) {
    $rows = foreach ($d in $Devices) {
        if ($d.Class -and $d.Class -notlike 'WINDOWS_*') { continue }     # nur Windows-Geraete
        if ($d.Class -like 'WINDOWS_SERVER*') { continue }                # Server verwaltet Patch Pilot nicht
        $j = $Fields[[long]$d.Id]
        $pp = Get-PPKProp $j 'pp'
        $s = Get-PPKStatus $j $Now
        $win = ((Get-PPKText $j 'wv') + ' ' + (Get-PPKText $j 'wb')).Trim()
        if (-not $win) { $win = (($d.OsRelease + ' ' + $d.OsBuild).Trim()) }
        $mz = Get-PPKReportTime $j
        $neu = ''; if ([string](Get-PPKProp $pp 'rbp') -eq 'True') { $neu = 'ja (PP)' } elseif ([string](Get-PPKProp $j 'rp') -eq 'True') { $neu = 'ja (Windows)' } elseif ($j) { $neu = 'nein' }
        $cx = Get-PPKProp $pp 'cx'; $cxt = ''; if ($cx) { $cxt = ((Get-PPKText $cx 'iv') + ' (' + (Get-PPKText $cx 'fr') + ')') }
        [pscustomobject]@{
            Ampel = $s[0]; Grund = $s[1]; PC = $d.Name; Id = [long]$d.Id; Offline = [bool]$d.Offline
            Organisation = [string]$Orgs[[long]$d.OrgId]; Standort = [string]$Locs[[long]$d.LocId]
            Online = (Get-PPKOnlineText $d $Now); Windows = $win
            Hersteller = (Get-PPKText $j 'mf'); Modell = (Get-PPKText $j 'md'); Build = (ConvertTo-PPKBuild (Get-PPKText $j 'wb')); Baugleich = ''
            PatchPilot = (Get-PPKText $pp 'v'); LetzterLauf = (Get-PPKText $pp 'lr'); NaechsterLauf = (Get-PPKText $pp 'nx')
            Ergebnis = (Get-PPKText $pp 'res'); Fehltage = (Get-PPKText $pp 'ad')
            Neustart = $neu; PauseBis = (Get-PPKText $pp 'pu'); Notaus = (Get-PPKText $pp 'na')
            Schalter = (Get-PPKText $pp 'sw'); Citrix = $cxt
            Meldung = $(if ($mz) { $mz.ToString('yyyy-MM-dd HH:mm') } else { '' }); Detail = (Get-PPKDetail $j)
        }
    }
    $rows = @($rows)
    Set-PPKCompare $rows
    $order = @{ Rot = 0; Gelb = 1; Grau = 2; Gruen = 3 }
    return @($rows | Sort-Object @{ e = { $order[$_.Ampel] } }, PC)
}
function Get-PPKSummary($Rows) {
    $r = @($Rows)
    if ($r.Count -eq 0) { return 'Keine Windows-PCs gefunden.' }
    $c = @{ Rot = 0; Gelb = 0; Grau = 0; Gruen = 0 }
    foreach ($x in $r) { $c[$x.Ampel]++ }
    $vers = ($r | Where-Object { $_.PatchPilot } | Group-Object PatchPilot | Sort-Object Name -Descending | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ', '
    $txt = "{0} PCs | Gruen {1} | Gelb {2} | Rot {3} | ohne Meldung {4}" -f $r.Count, $c.Gruen, $c.Gelb, $c.Rot, $c.Grau
    if ($vers) { $txt += " | Patch Pilot: $vers" }
    return $txt
}
function Export-PPKCsv($Rows, [string]$Path) {
    @($Rows) | Select-Object Ampel, Grund, PC, Organisation, Standort, Online, Windows, Hersteller, Modell, Baugleich, PatchPilot, LetzterLauf, NaechsterLauf, Ergebnis, Fehltage, Neustart, PauseBis, Notaus, Schalter, Citrix, Meldung |
        Export-Csv -LiteralPath $Path -Delimiter ';' -NoTypeInformation -Encoding UTF8
}
# Diagnose: nur FELDNAMEN (keine Werte) der ersten Antwort, um die Doku-Annahmen zu pruefen
function Write-PPKFieldNames($Access, [string]$Path) {
    $out = @("Patch Pilot Konsole $script:PPKVersion - Feldnamen (ohne Werte), " + (Get-Date).ToString('yyyy-MM-dd HH:mm'), "API-Pfad: /$script:PPKApi/")
    $d = @(Invoke-PPKGet $Access 'devices-detailed' @{ pageSize = 1 })
    if ($d.Count -gt 0) {
        $out += 'devices-detailed: ' + (($d[0].PSObject.Properties | ForEach-Object { $_.Name }) -join ', ')
        if ($d[0].os) { $out += 'devices-detailed.os: ' + (($d[0].os.PSObject.Properties | ForEach-Object { $_.Name }) -join ', ') }
    } else { $out += 'devices-detailed: keine Geraete' }
    $r = Invoke-PPKGet $Access 'queries/custom-fields' @{ fields = $script:PPKField; pageSize = 1 }
    $out += 'queries/custom-fields: ' + (($r.PSObject.Properties | ForEach-Object { $_.Name }) -join ', ')
    $res = @(); if ($null -ne $r.results) { $res = @($r.results) }
    if ($res.Count -gt 0) {
        $out += 'queries/custom-fields.results[0]: ' + (($res[0].PSObject.Properties | ForEach-Object { $_.Name }) -join ', ')
        if ($res[0].fields) { $out += 'queries/custom-fields.results[0].fields: ' + (($res[0].fields.PSObject.Properties | ForEach-Object { $_.Name }) -join ', ') }
    }
    [IO.File]::WriteAllLines($Path, [string[]]$out)
}

# ---------------- Ab 0.2.0: Notaus fuer einen PC (Buddy 24.11.) ----------------
# Startet das NinjaOne-Skript Notaus-PatchPilot auf einem Geraet. Weg wie im bewaehrten Modul "NinjaOne"
# (Invoke-NinjaOneDeviceScript): POST /v2/device/{id}/script/run, Body type=SCRIPT, id=<Skript-ID>,
# runAs=system; Erfolg = HTTP 204 (Skript wird an den Agenten uebergeben, Ergebnis im Aktivitaetsprotokoll).
# Mit Client-Credentials lehnt NinjaOne das ab (Test 26.11.: 403 user_context_required). Ab 0.3.0 kommt der
# Token aus der gespeicherten Anmeldung als Person (Konsole-Aktion.ps1, nur mit Administratorrechten/UAC).
function New-PPKScriptBody([long]$ScriptId) {
    return (@{ type = 'SCRIPT'; id = $ScriptId; runAs = 'system' } | ConvertTo-Json -Compress)
}
function Start-PPKNotaus([string]$Instance, [string]$Token, [long]$DeviceId, [long]$ScriptId) {
    $h = @{ Authorization = "Bearer $Token"; Accept = 'application/json' }
    $uri = "https://{0}/{1}/device/{2}/script/run" -f $Instance, $script:PPKApi, $DeviceId
    $r = Invoke-WebRequest -Method Post -Uri $uri -Headers $h -Body (New-PPKScriptBody $ScriptId) -ContentType 'application/json' -UseBasicParsing
    return [int]$r.StatusCode
}
# ---------------- Ab 0.3.0: Audit (Buddy 26./27.11.) ----------------
# Jede Aktion der Konsole geht ueber dbo.AuditEintrag in die Bericht-Datenbank (Write-PPBAudit in
# Bericht-Daten.ps1). Verbindung aus Konsole-Einstellungen.json neben diesem Skript, sonst Standard
# .\SQLEXPRESS / PatchPilot (gleicher Server wie Patch Pilot Bericht).
$script:PPKHome = $PSScriptRoot
function Get-PPKAuditConn {
    $srv = '.\SQLEXPRESS'; $db = 'PatchPilot'
    $f = Join-Path $script:PPKHome 'Konsole-Einstellungen.json'
    if (Test-Path -LiteralPath $f) { try { $j = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json; if ($j.SqlServer) { $srv = [string]$j.SqlServer }; if ($j.Datenbank) { $db = [string]$j.Datenbank } } catch { } }
    return (New-PPBConnString $srv $db ('PatchPilot-Konsole ' + $script:PPKVersion))
}
