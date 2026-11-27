# Patch Pilot Konsole 0.3.0 – Einrichtung

Neu gegenüber 0.2.0:
- **Notaus mit Browser-Anmeldung (Option A, am 26.11. erfolgreich getestet):** einmal bei NinjaOne anmelden, danach ohne Browser. Jeder Notaus nur nach **UAC mit Admin-Kennung**.
- **Audit:** jede Aktion der Konsole steht mit Kennung, Uhrzeit, PC im Audit-Protokoll der Bericht-Datenbank (siehe `Anleitung-Bericht-Einrichtung.md`).
- **Knopf „Jetzt abgleichen“:** startet den Datenbank-Abgleich sofort (UAC).
- **Knopf „Notaus-Anmeldung neu“:** gespeicherte NinjaOne-Anmeldung löschen und neu anmelden (UAC).
- Nicht mehr nötig: Skript-ID eintragen. Die Konsole sucht das Skript `Notaus-PatchPilot` selbst.
- Behoben: Unter PowerShell 5.1 konnte die Geräteliste bei genau einer Antwortseite falsch gelesen werden.

**Passt zu:** Patch Pilot **0.20.2** (schreibt das Feld selbst). Notaus wirkt ab **0.10.24 / 0.20.2**. **Bericht 1.0** vorher einrichten (für das Audit).

## Reihenfolge
1. Bericht 1.0 einrichten (`Anleitung-Bericht-Einrichtung.md`)
2. Notaus-Skript in der Bibliothek (aus 0.2.0, falls noch nicht da)
3. NinjaOne-App für den Notaus (falls vom Test V2.1 noch nicht da)
4. Konsole starten

## 2. Notaus-Skript in die Bibliothek
1. **Administration → Bibliothek → Automatisierung** [?], neues Skript.
2. Name **genau** `Notaus-PatchPilot V1.0` (die Konsole sucht nach „Notaus-PatchPilot“, es darf nur **ein** Skript so beginnen), Sprache **PowerShell**, Betriebssystem **Windows**, Ausführen als **System**, keine Parameter.
3. Inhalt von `Notaus-PatchPilot-NinjaOne_V1.0.ps1.txt` einfügen, speichern.

Ergebnis im Aktivitätsprotokoll: **0** = Notaus ausgeführt, **3** = mit Fehlern, **4** = Patch Pilot nicht installiert, **5** = Patch Pilot zu alt (nichts getan).

## 3. NinjaOne-App für den Notaus
Schon für den Test V2.1 angelegt? Dann nichts tun. Die Anmeldung aus dem Test wird übernommen (gleiche Datei).

Sonst in NinjaOne das Fenster **Client-Anwendung hinzufügen**:
- **Anwendungs-Plattform:** **Web (PHP, Java, .Net Core etc.)**
- **Name:** `PatchPilot-Konsole Notaus`
- **Umleitungs-URIs:** `http://localhost:9090/`
- **Scope:** **Überwachen** und **Verwalten**
- **Erlaubte Grant-Typen:** **Berechtigungscode** und **Aktualisierungstoken**
- **Hinzufügen**, dann **Client-ID** und **Clientschlüssel** kopieren.

## 4. Konsole starten
`Einrichten.bat` (siehe `Anleitung-Bericht-Einrichtung.md`) kopiert die Konsole nach `C:\PatchPilot-Konsole` und legt das Desktop-Symbol **Patch Pilot Konsole** an. Doppelklick darauf (ohne Adminrechte). Die Liste lädt mit dem gespeicherten Lese-Zugang wie bisher. Den alten Konsolen-Ordner kannst du danach löschen.

### Notaus
1. PC anklicken → **Notaus für gewählten PC** → Rückfrage mit **Ja**.
2. **Benutzerkontensteuerung**: mit Admin-Kennung bestätigen. Diese Kennung steht im Audit.
3. Ein PowerShell-Fenster zeigt den Ablauf. Nur beim ersten Mal: Client-ID und Clientschlüssel eingeben, Browser-Anmeldung bei NinjaOne.
4. Ergebnis: Meldung in der Konsole; in NinjaOne im Aktivitätsprotokoll des PCs; Spalte **Notaus** nach **Aktualisieren** (1–3 Minuten).

Ist der PC laut NinjaOne aus, startet die Konsole nichts (NinjaOne holt Skripte nicht nach).

## Ampel
| Farbe | Bedeutung |
|---|---|
| Rot | ab 5 Fehltagen oder IT-Meldung 1000 / 1001 / 1003 / 1004 in den letzten 8 Tagen |
| Gelb | Neustart ausstehend, 1–4 Fehltage, Notaus in den letzten 8 Tagen, Meldung älter als 8 Tage, Funktionsupdate von Microsoft zurückgehalten, Citrix-Problem, Fehler im Log, Windows unter Stichtag |
| Grau | keine Meldung, oder nur Collector-Daten (Patch Pilot vor 0.20.2) |
| Grün | in Ordnung |

Die Spalte **Baugleich** ändert die Ampel nicht. Sie zeigt nur Lücken: z. B. „unter baugleichen: bester Stand 26200.9168 (5 von 6 PCs)“.

## Fehlermeldungen
| Meldung | Was tun |
|---|---|
| 401 beim Lesen | Lese-Zugang prüfen → Knopf **Zugang** |
| 403 beim Lesen | Lese-Zugang braucht Scope **Überwachen** |
| Anmeldung bei NinjaOne fehlgeschlagen oder abgebrochen | Knopf **Notaus-Anmeldung neu** |
| keine Berechtigung | App braucht Scope **Verwalten**, dein NinjaOne-Konto das Recht, Skripte auszuführen |
| Skript Notaus-PatchPilot oder PC nicht gefunden | Skriptname in der Bibliothek prüfen (Schritt 2) |
| Aufgabe PatchPilot-Bericht-Abgleich fehlt | `Bericht-Einrichten.ps1` ausführen |
| UAC abgelehnt | nichts passiert, steht im Audit |
| Audit-Datenbank nicht erreichbar | Aktion läuft trotzdem, Eintrag im Ereignisprotokoll (Anwendung, Quelle PatchPilot-Bericht, ID 110). SQL-Dienst prüfen |

## Datenschutz
- Benutzernamen und IP-Adressen der PCs werden sofort verworfen, nie angezeigt, nie im CSV, nicht in der Datenbank.
- Im Audit stehen nur die Kennungen der Bediener (gewollt, für Audits).
- NinjaOne-Anmeldung: `C:\ProgramData\PatchPilot-Konsole\anmeldung-notaus.bin`, verschlüsselt, nur Administratoren und SYSTEM.

## Was ist noch nicht geprüft?
- In der Cloud: 63 Tests Konsole (Syntax, Fenster-Aufbau, Datenlogik, Notaus-Bausteine) + 75 Tests Bericht gegen echten SQL Server. **Offen: PowerShell 5.1 unter Windows**, UAC-Ablauf aus der Konsole, Audit mit Windows-Anmeldung.
- Option A Lauf 2 (ohne Browser) aus dem Test V2.1 steht noch aus.
- Wie lange die gespeicherte NinjaOne-Anmeldung gilt (steht nicht in der Doku).
- Deutsche Namen mit [?].
