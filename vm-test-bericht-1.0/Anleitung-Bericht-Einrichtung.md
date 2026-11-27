# Patch Pilot Bericht 1.0 – Einrichtung

**Was ist das?** Eine Datenbank mit dem Updatestand aller PCs. Täglich holt eine Aufgabe alles aus dem Feld `updateStatusQuoData` (Status-quo-Scan) aus NinjaOne und schreibt es in die Datenbank. Andere Programme (Excel, Power BI, eigene Skripte) lesen die Datenbank direkt. Dazu: Backup und ein Audit-Protokoll für jede Aktion.

**Wo:** auf deinem Arbeitsserver (SQL Server Express).

## Was ist in der ZIP?
| Ordner / Datei | Wofür |
|---|---|
| `Einrichten.bat` | **richtet alles ein** (Doppelklick) |
| `PatchPilot-Bericht\` | Datenbank, täglicher Abgleich, Audit-Prüfung (auf den Server) |
| `PatchPilot-Konsole\` | Konsole 0.3.0 (siehe `Anleitung-Konsole-Einrichtung.md`) |
| `Notaus-PatchPilot-NinjaOne_V1.0.ps1.txt` | NinjaOne-Skript für den Notaus (unverändert) |

Die `.ps1`-Dateien in den Ordnern sind fertig zum Starten (nicht umbenennen).

## Reihenfolge
1. SQL Server Express installieren
2. `Einrichten.bat` doppelklicken (Bericht **und** Konsole)
3. Prüfen

---

## 1. SQL Server Express installieren (einmalig)
1. Bei Microsoft „SQL Server 2022 Express“ herunterladen (kostenlos).
2. Den Installer **mit dem Admin-Konto** starten, mit dem du später auch `Bericht-Einrichten.ps1` startest.
3. Installationsart: die **erste Option** wählen, **Standard** (englisch „Basic“). **Nicht** „Benutzerdefiniert“ und nicht „Medien herunterladen“. [Quelle für „Standard“: deutsche G-DATA-Anleitung zu SQL Server 2022 Express; heißt die Option bei dir anders, einfach die erste nehmen.]
4. Lizenz annehmen, Zielordner lassen, installieren. Fertig.

Ergebnis: Instanz `SQLEXPRESS`. Das Konto aus Schritt 2 ist dort Administrator [V: so bei „Standard“ üblich; prüft `Bericht-Einrichten.ps1`, meldet sonst einen Fehler].
SQL Server Management Studio brauchst du **nicht**.

**Schon ein anderer SQL Server installiert?** `Einrichten.bat` sucht ihn selbst: zuerst `SQLEXPRESS`, sonst die Standardinstanz (`MSSQLSERVER`), sonst eine andere. **Evaluation Edition** funktioniert, läuft aber nur **180 Tage**, danach startet der SQL-Dienst nicht mehr. Für den Dauerbetrieb Express installieren; das Einrichten-Fenster warnt dich.

## 2. Einrichten per Doppelklick
1. ZIP auf dem Server entpacken (egal wohin).
2. **`Einrichten.bat`** doppelklicken.
3. **Benutzerkontensteuerung**: mit dem Admin-Konto bestätigen.

Fertig. Der Rest läuft allein:
- **Lese-Zugang:** Hast du die Konsole auf diesem Server schon benutzt, wird ihr Lese-Zugang automatisch übernommen. Nur wenn keiner da ist, fragt das Fenster einmal nach Client-ID und Clientschlüssel (Scope **Überwachen**, Grant-Typ **Client-Anmeldeinformationen**).
- **Konsole:** wird nach `C:\PatchPilot-Konsole` kopiert, auf dem Desktop erscheint **Patch Pilot Konsole**.
- **Erster Abgleich:** startet automatisch, das Ergebnis steht am Ende im Fenster.

Das Skript legt an:
| Was | Wo |
|---|---|
| Programmordner | `C:\PatchPilot-Bericht` (nur Administratoren und SYSTEM) |
| Datenbank `PatchPilot` | `C:\PatchPilot-Bericht\Daten` |
| Backup | `C:\PatchPilot-Bericht\Daten\Backup` (täglich, 14 Tage aufbewahrt) |
| Log | `C:\PatchPilot-Bericht\Logs` |
| Audit als Text | `C:\PatchPilot-Bericht\Logs\Audit\Audit_JJJJ-MM.txt` (5 Jahre) |
| Lese-Zugang | `C:\PatchPilot-Bericht\Zugang` (verschlüsselt, nur Administratoren/SYSTEM) |
| Geplante Aufgabe | `PatchPilot-Bericht-Abgleich`, täglich 06:00, unter SYSTEM |
| Ereignisprotokoll | „Anwendung“, Quelle `PatchPilot-Bericht` |
| Konsole | `C:\PatchPilot-Konsole` (Benutzer nur lesen) + Desktop-Symbol **Patch Pilot Konsole** für alle Benutzer |

Mehrfach ausführbar, vorhandene Daten bleiben. Für ein Update einfach die neue ZIP entpacken und wieder `Einrichten.bat` doppelklicken.

**Wer darf was in der Datenbank?**
- Konsolen-Bediener: Standard = der angemeldete Benutzer. Weitere Konten/AD-Gruppen: `-Bediener "DOMAENE\konto"` (mehrere mit Komma).
- Administratoren des Servers: lesen + Audit-Eintrag (für die Aktionen mit UAC).
- Nur lesen für andere Programme: `-Leser "DOMAENE\Gruppe"` (AD-Gruppe).
- Niemand außer dem Abgleich (SYSTEM) schreibt Daten.

## 3. Prüfen
1. `C:\PatchPilot-Bericht\Logs\Abgleich_JJJJ-MM.log` öffnen: letzte Zeile „Ende | ok, … PCs“.
2. Rechtsklick auf `C:\PatchPilot-Bericht\Bericht-Audit-Pruefen.ps1` → **Mit PowerShell ausführen**. Erwartet: „Audit-Protokoll unverändert“.
3. Desktop-Symbol **Patch Pilot Konsole** starten.

---

## Daten abfragen (für andere Programme)
Verbindung: Server `SERVERNAME\SQLEXPRESS` (Standardinstanz: nur `SERVERNAME`), Datenbank `PatchPilot`, Windows-Anmeldung.
Excel: **Daten → Daten abrufen → Aus Datenbank → Aus SQL Server-Datenbank** [?: Menünamen in deiner Excel-Version prüfen].

| Sicht | Inhalt |
|---|---|
| `v_Updatestand` | aktueller Stand pro PC (Ampel, Windows-Build, letzte Updates, Neustart, Fehltage, Patch-Pilot-Version …) |
| `v_Auffaellig` | nur PCs mit Ampel Rot/Gelb |
| `v_NeustartOffen` | PCs mit ausstehendem Neustart |
| `v_UnterStichtag` | PCs unter dem Windows-Stichtag |
| `v_Updates` | pro PC und KB-Nummer: installiert / fehlgeschlagen, erstmals und zuletzt gesehen |
| `v_Verlauf` | Stand pro PC und Tag (400 Tage) |
| `v_Feld`, `v_FeldPatchPilot` | alle Werte aus dem Feld, auch neue, die noch keine eigene Spalte haben |
| `v_Audit` | Audit-Protokoll |

Keine Benutzernamen oder IP-Adressen der PCs in der Datenbank.

## Audit
Jede Aktion steht im Audit mit: **wer** (Windows-/AD-Kennung), **wann** (Uhrzeit des SQL Servers), **von welchem PC**, **für welchen PC**, **was**, **Ergebnis**, **Programm**.
Beispiel einer Zeile in `Audit_2026-11.txt`:
`2026-11-27 09:14:03 | DOMAENE\adm-konto | von SERVER01 | fuer PC-4567 | Notaus | Skript Notaus-PatchPilot | an NinjaOne uebergeben | Konsole 0.3.0 | Nr 42 | 3f9a…`

Erfasst: Einrichtung, jeder Abgleich, Konsole gestartet/beendet, CSV-Export, Lese-Zugang geändert, Feldnamen prüfen, Notaus (auch abgelehnt/PC aus/UAC abgebrochen), Jetzt abgleichen, Notaus-Anmeldung neu, Audit-Prüfung.

**Schutz (nur das Programm schreibt):**
- Zeit und Benutzer setzt der SQL Server selbst, nicht das Programm.
- Direktes Schreiben, Ändern oder Löschen in der Audit-Tabelle ist für alle Rollen gesperrt. Ändern ist immer verboten, Löschen nur für Einträge älter als 5 Jahre.
- Jede Zeile enthält eine Prüfsumme über sich und die Zeile davor (Kette). Eine geänderte oder gelöschte Zeile fällt bei `Bericht-Audit-Pruefen.ps1` auf, in der Datenbank und in den Textdateien.
- Textdateien: nur Administratoren und SYSTEM haben Zugriff.
- Ist die Datenbank nicht erreichbar, steht der Eintrag im Windows-Ereignisprotokoll (Anwendung, Quelle `PatchPilot-Bericht`, ID 110).

**Grenzen (ehrlich):**
- Ein SQL-Administrator (sysadmin) kann technisch alles ändern. Die Prüfsummen-Kette macht das **sichtbar**, nicht unmöglich.
- Das Backup liegt auf demselben Laufwerk (wie gewünscht „vorerst“). Fällt das Laufwerk aus, sind Datenbank und Backup weg. Später auf ein anderes Laufwerk/Netzlaufwerk: `BackupOrdner` in `Bericht-Einstellungen.json`.

## Ereignisprotokoll (Anwendung, Quelle PatchPilot-Bericht)
| ID | Bedeutung |
|---|---|
| 100 | Audit-Eintrag geschrieben |
| 110 | Audit-Datenbank nicht erreichbar, Eintrag nur hier |
| 200 | Abgleich ok |
| 201 | Abgleich mit Fehlern (Grund im Text) |
| 210 | Backup geschrieben (fehlgeschlagen: in 201) |
| 301 | Audit-Kette beschädigt (prüft jeder Abgleich) |

## Was ist noch nicht geprüft?
- In der Cloud getestet gegen einen echten **SQL Server 2022 Express** (Linux-Container, PowerShell 7): Datenbank anlegen (2×), 3 Abgleiche, Backup, Audit-Schutz, Manipulation erkennen, Rollen: **75/75 ok**. Konsole: **63/63 ok**.
- **Offen: PowerShell 5.1 unter Windows**, Windows-Anmeldung am SQL Server, Rechte der Ordner, geplante Aufgabe unter SYSTEM, UAC-Ablauf, Übernahme des Konsolen-Zugangs, Desktop-Symbol (Einrichten ist Windows-Technik, in der Cloud nur auf Syntax geprüft). Erst der echte Test auf deinem Server zeigt das.
- Deutsche Namen mit [?].
