#requires -Version 5.1
<#
=====================================================================
Konsole-Aktion  (Patch Pilot Konsole 0.3.0, 27.11.2026)
=====================================================================
ZWECK
  Fuehrt eine Aktion der Konsole mit Administratorrechten aus. Die Konsole startet dieses Skript
  per UAC (Buddy 25.11.: jeder direkte Skriptstart nur nach UAC mit Admin-Kennung). Damit steht im
  Audit die Admin-Kennung, mit der die UAC bestaetigt wurde (Buddy 27.11.: wer hat was wann wo gemacht).
AKTIONEN
  Notaus        Notaus-PatchPilot auf einem PC starten (NinjaOne-API, POST /v2/device/<ID>/script/run)
  Abgleich      geplante Aufgabe PatchPilot-Bericht-Abgleich jetzt starten
  AnmeldungNeu  gespeicherte NinjaOne-Anmeldung loeschen und neu im Browser anmelden
ANMELDUNG (Option A, getestet 26.11. mit Test-NinjaOne-Notaus-Anmeldung V2.1)
  Web-App (Anwendungs-Plattform "Web", Grant-Typen Berechtigungscode + Aktualisierungstoken,
  Scope Ueberwachen + Verwalten, Umleitungs-URI http://localhost:9090/). Einmal im Browser anmelden,
  danach Aktualisierungstoken. Ablage C:\ProgramData\PatchPilot-Konsole\anmeldung-notaus.bin
  (verschluesselt, DPAPI des Rechners, Ordner nur Administratoren und SYSTEM). Gleiche Datei wie der Test:
  wer den Test schon gemacht hat, muss sich nicht neu anmelden.
EXITCODES (die Konsole zeigt sie im Klartext)
  0 ok | 2 Anmeldung fehlgeschlagen/abgebrochen | 3 keine Berechtigung | 4 Skript oder PC nicht gefunden
  5 PC aus | 6 sonstiger Fehler | 7 Aufgabe fehlt | 10 ohne Administratorrechte gestartet
=====================================================================
#>
param([ValidateSet('Notaus', 'Abgleich', 'AnmeldungNeu')][string]$Aktion, [long]$GeraetId = 0, [string]$PC = '', [string]$Instanz = 'eu.ninjarmm.com')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Konsole-Daten.ps1')
. (Join-Path $PSScriptRoot 'Bericht-Daten.ps1')
$Prog = 'Konsole ' + $script:PPKVersion
$Redirect = 'http://localhost:9090/'
$Scope = 'monitoring management offline_access'
$Dir = Join-Path $env:ProgramData 'PatchPilot-Konsole'
$Store = Join-Path $Dir 'anmeldung-notaus.bin'
$Conn = Get-PPKAuditConn
function Say([string]$t, [string]$c = 'Gray') { Write-Host ('{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $t) -ForegroundColor $c }
function Audit([string]$Was, [string]$Details, [string]$Erg) { $ok = Write-PPBAudit $Conn $PC $Was $Details $Erg $Prog; if (-not $ok) { Say 'Hinweis: Audit-Datenbank nicht erreichbar, Eintrag steht im Windows-Ereignisprotokoll.' 'Yellow' } }
function Get-HttpCode($e) { try { return [int]$e.Exception.Response.StatusCode } catch { return 0 } }

# ---- Browser-Anmeldung (Code auf http://localhost:9090/ abfangen, 3 Minuten) ----
function Get-AuthCode([string]$cid, [string]$sec) {
    $state = [guid]::NewGuid().ToString('N')
    $q = 'response_type=code&client_id={0}&client_secret={1}&redirect_uri={2}&scope={3}&state={4}' -f [uri]::EscapeDataString($cid), [uri]::EscapeDataString($sec), [uri]::EscapeDataString($Redirect), [uri]::EscapeDataString($Scope), $state
    $l = New-Object Net.HttpListener; $l.Prefixes.Add($Redirect)
    try { $l.Start() } catch { throw 'Port 9090 belegt oder gesperrt. Programm schliessen, das den Port nutzt, und erneut versuchen.' }
    try {
        Say 'Browser oeffnet NinjaOne: bitte anmelden und zustimmen (3 Minuten Zeit).' 'Yellow'
        Start-Process ('https://{0}/ws/oauth/authorize?{1}' -f $Instanz, $q)
        $ar = $l.BeginGetContext($null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(180000)) { throw 'Keine Anmeldung innerhalb von 3 Minuten.' }
        $ctx = $l.EndGetContext($ar)
        $code = $ctx.Request.QueryString['code']; $st = $ctx.Request.QueryString['state']; $err = $ctx.Request.QueryString['error']
        $msg = if ($code) { 'Anmeldung angekommen. Dieses Fenster schliessen.' } else { 'Anmeldung fehlgeschlagen: ' + $err }
        $b = [Text.Encoding]::UTF8.GetBytes('<html><body style="font-family:Segoe UI"><h3>Patch Pilot Konsole</h3><p>' + [Net.WebUtility]::HtmlEncode($msg) + '</p></body></html>')
        $ctx.Response.ContentType = 'text/html; charset=utf-8'; $ctx.Response.OutputStream.Write($b, 0, $b.Length); $ctx.Response.Close()
        if (-not $code) { throw ('NinjaOne meldet: ' + $err + ' ' + $ctx.Request.QueryString['error_description']) }
        if ($st -ne $state) { throw 'Antwort passt nicht zur Anfrage (state).' }
        return $code
    } finally { $l.Stop(); $l.Close() }
}
function Get-Token($body) { return Invoke-RestMethod -Method Post -Uri "https://$Instanz/ws/oauth/token" -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -Body $body }
# Zugangs-Token holen: gespeicherter Aktualisierungstoken, sonst Browser. Speichert neuen Aktualisierungstoken.
function Get-ActionToken {
    $login = $null; try { $login = Read-PPBSecret $Store } catch { $login = $null }
    $t = $null
    if ($login -and $login.rt) {
        try { $t = Get-Token @{ grant_type = 'refresh_token'; client_id = $login.cid; client_secret = $login.sec; refresh_token = $login.rt; scope = $Scope }; Say 'Anmeldung: gespeichert, ohne Browser.' }
        catch { Say 'Gespeicherte Anmeldung abgelaufen oder ungueltig: neue Anmeldung im Browser.' 'Yellow'; $t = $null }
    }
    if (-not $t) {
        $cid = $null; $sec = $null; if ($login) { $cid = [string]$login.cid; $sec = [string]$login.sec }
        if (-not $cid) {
            Write-Host 'NinjaOne-App fuer den Notaus (Anwendungs-Plattform "Web", siehe Anleitung):' -ForegroundColor Yellow
            $cid = (Read-Host 'Client-ID').Trim()
            $ss = Read-Host 'Clientschluessel' -AsSecureString
            $sec = (New-Object Management.Automation.PSCredential('x', $ss)).GetNetworkCredential().Password
        }
        $code = Get-AuthCode $cid $sec
        $t = Get-Token @{ grant_type = 'authorization_code'; code = $code; redirect_uri = $Redirect; client_id = $cid; client_secret = $sec; scope = $Scope }
        Say 'Anmeldung: ok im Browser.'
        $login = [pscustomobject]@{ cid = $cid; sec = $sec; rt = ''; saved = '' }
    }
    if ([string]$t.refresh_token) {
        Protect-PPBFolder $Dir
        Save-PPBSecret $Store ([pscustomobject]@{ cid = $login.cid; sec = $login.sec; rt = [string]$t.refresh_token; saved = (Get-Date -Format 'dd.MM.yyyy HH:mm') })
    }
    return [string]$t.access_token
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Say 'Ohne Administratorrechte gestartet: abgebrochen.' 'Red'; exit 10 }
$Host.UI.RawUI.WindowTitle = "Patch Pilot Konsole - $Aktion $PC"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$exit = 6
try {
    switch ($Aktion) {
        'Abgleich' {
            Audit 'Abgleich angestossen' 'Knopf Jetzt abgleichen' 'angefordert'
            if (-not (Get-ScheduledTask -TaskName $script:PPBTask -ErrorAction SilentlyContinue)) { Audit 'Abgleich angestossen' '' ('FEHLER: Aufgabe ' + $script:PPBTask + ' fehlt (Bericht-Einrichten.ps1 ausfuehren)'); $exit = 7; break }
            Start-ScheduledTask -TaskName $script:PPBTask
            Audit 'Abgleich angestossen' ('Aufgabe ' + $script:PPBTask) 'gestartet'
            Say 'Abgleich gestartet. Er laeuft im Hintergrund (meist 1-3 Minuten).' 'Green'
            $exit = 0
        }
        'AnmeldungNeu' {
            Audit 'Notaus-Anmeldung neu' '' 'angefordert'
            if (Test-Path -LiteralPath $Store) { Remove-Item -LiteralPath $Store -Force }
            try { [void](Get-ActionToken) } catch { Audit 'Notaus-Anmeldung neu' '' ('FEHLER: ' + $_.Exception.Message); Say ('Anmeldung fehlgeschlagen: ' + $_.Exception.Message) 'Red'; $exit = 2; break }
            Audit 'Notaus-Anmeldung neu' 'Anmeldung gespeichert (nur Administratoren/SYSTEM)' 'ok'
            Say 'Neue Anmeldung gespeichert.' 'Green'
            $exit = 0
        }
        'Notaus' {
            Audit 'Notaus' ('Geraete-ID ' + $GeraetId) 'angefordert'
            try { $tok = Get-ActionToken } catch {
                $c = Get-HttpCode $_; $t = $(if ($c) { Get-PPKHttpText $c } else { $_.Exception.Message })
                Audit 'Notaus' 'Anmeldung' ('FEHLER: Anmeldung fehlgeschlagen: ' + $t); Say ('Anmeldung fehlgeschlagen: ' + $t) 'Red'; $exit = 2; break
            }
            $h = @{ Authorization = 'Bearer ' + $tok; Accept = 'application/json' }
            $d = Invoke-RestMethod -Method Get -Uri "https://$Instanz/v2/device/$GeraetId" -Headers $h -UseBasicParsing
            $name = [string]$d.systemName; if (-not $name) { $name = [string]$d.displayName }
            if ($PC -and $name -and $name -ne $PC) { Audit 'Notaus' ('Geraete-ID ' + $GeraetId + ' ist ' + $name) 'FEHLER: PC-Name passt nicht, nichts gestartet'; Say "Geraete-ID gehoert zu $name, nicht $PC. Nichts gestartet." 'Red'; $exit = 4; break }
            if ([bool]$d.offline) { Audit 'Notaus' '' 'nicht gestartet: PC laut NinjaOne aus'; Say "$PC ist laut NinjaOne aus. Nichts gestartet." 'Yellow'; $exit = 5; break }
            $all = @(Invoke-RestMethod -Method Get -Uri "https://$Instanz/v2/automation/scripts" -Headers $h -UseBasicParsing)
            if ($all.Count -eq 1 -and $all[0] -is [array]) { $all = @($all[0]) }
            $hit = @($all | Where-Object { [string]$_.name -like 'Notaus-PatchPilot*' })
            if ($hit.Count -ne 1) { Audit 'Notaus' ('{0} Skripte Notaus-PatchPilot... in der Bibliothek' -f $hit.Count) 'FEHLER: erwartet genau 1, nichts gestartet'; Say ('{0} Skripte "Notaus-PatchPilot..." gefunden, erwartet genau 1. Nichts gestartet.' -f $hit.Count) 'Red'; $exit = 4; break }
            try {
                $code = Start-PPKNotaus $Instanz $tok $GeraetId ([long]$hit[0].id)
                Audit 'Notaus' ('Skript ' + [string]$hit[0].name + ' (ID ' + $hit[0].id + ')') ('an NinjaOne uebergeben (HTTP ' + $code + ')')
                Say "Notaus fuer $PC an NinjaOne uebergeben (HTTP $code)." 'Green'
                $exit = 0
            } catch {
                $c = Get-HttpCode $_; $t = $(if ($c) { Get-PPKHttpText $c } else { $_.Exception.Message })
                if ($c -eq 403) { $t = '403 = keine Berechtigung (App braucht Scope Verwalten, Ihr NinjaOne-Konto das Recht, Skripte auszufuehren)'; $exit = 3 } elseif ($c -eq 404) { $exit = 4 } else { $exit = 6 }
                Audit 'Notaus' ('Skript-ID ' + $hit[0].id) ('FEHLER: ' + $t); Say ('Notaus nicht gestartet: ' + $t) 'Red'
            }
        }
    }
} catch {
    $c = Get-HttpCode $_; $t = $(if ($c) { Get-PPKHttpText $c } else { $_.Exception.Message })
    Audit $Aktion '' ('FEHLER: ' + $t); Say ('Fehler: ' + $t) 'Red'; $exit = 6
}
if ($exit -ne 0) { Read-Host 'Enter zum Schliessen' } else { Start-Sleep -Seconds 2 }
exit $exit
