/* =====================================================================
   Bericht-Datenbank.sql  (Patch Pilot Bericht 1.0, 27.11.2026)
   =====================================================================
   Legt Tabellen, Sichten, Audit-Schutz und Rollen in der Datenbank PatchPilot an.
   Wird von Bericht-Einrichten.ps1 ausgefuehrt (mehrfach ausfuehrbar, vorhandene Daten bleiben).
   Benoetigt SQL Server 2016 oder neuer (JSON-Funktionen), z. B. SQL Server 2022 Express.

   TABELLEN
     Geraete      aktueller Stand pro PC (alles aus dem Feld updateStatusQuoData, Spalte FeldJson = komplett)
     Verlauf      ein Abbild pro PC und Tag (Aufbewahrung siehe Bericht-Einstellungen.json, Standard 400 Tage)
     Updates      pro PC und KB-Nummer: installiert / fehlgeschlagen, erstmals und zuletzt gesehen
     Abgleiche    jeder Abgleich mit Start, Ende, Ausloeser, Ergebnis
     Audit        Audit-Protokoll (Buddy 26./27.11.): wer, wann, von welchem PC, fuer welchen PC, was, Ergebnis
     Einstellungen  interne Werte (z. B. letzte in Textdatei geschriebene Audit-Zeile)

   AUDIT-SCHUTZ
     - Schreiben nur ueber dbo.AuditEintrag. Zeit (SYSDATETIME) und Benutzer (ORIGINAL_LOGIN = Windows-/
       AD-Kennung der Verbindung) setzt der SQL Server selbst, der Aufrufer kann sie nicht vorgeben.
     - Jede Zeile hat eine Pruefsumme (SHA-256), die die Pruefsumme der Zeile davor enthaelt (Kette).
       Wird eine Zeile geaendert oder geloescht, passt die Kette nicht mehr (Bericht-Audit-Pruefen.ps1).
     - INSERT/UPDATE/DELETE direkt auf dbo.Audit fuer alle Rollen verweigert. Trigger: Aendern immer
       verboten, Loeschen nur fuer Zeilen aelter als 5 Jahre (dbo.AuditAufraeumen).
     - Grenze: Mitglieder von sysadmin koennen technisch alles. Das macht die Kette sichtbar, nicht unmoeglich.

   DATENSCHUTZ
     Keine Benutzernamen oder IP-Adressen der PCs. Benutzernamen nur im Audit, und dort nur die der
     Bediener von Konsole/Abgleich (bewusste Ausnahme, Buddy 27.11.).
   ===================================================================== */
SET NOCOUNT ON;
GO

/* ---------------- Tabellen ---------------- */
IF OBJECT_ID(N'dbo.Geraete', N'U') IS NULL
CREATE TABLE dbo.Geraete (
    GeraetId        BIGINT          NOT NULL CONSTRAINT PK_Geraete PRIMARY KEY,
    PC              NVARCHAR(64)    NOT NULL,
    Organisation    NVARCHAR(128)   NULL,
    Standort        NVARCHAR(128)   NULL,
    Online          NVARCHAR(40)    NULL,
    Ampel           NVARCHAR(8)     NULL,
    Grund           NVARCHAR(2000)  NULL,
    Windows         NVARCHAR(40)    NULL,
    Build           NVARCHAR(20)    NULL,
    StichtagStatus  NVARCHAR(30)    NULL,
    NeustartWindows BIT             NULL,
    Hersteller      NVARCHAR(80)    NULL,
    Modell          NVARCHAR(120)   NULL,
    Baugleich       NVARCHAR(200)   NULL,
    PatchPilot      NVARCHAR(20)    NULL,
    Meldung         DATETIME2(0)    NULL,
    LetzterLauf     NVARCHAR(20)    NULL,
    LetzterErfolg   NVARCHAR(20)    NULL,
    NaechsterLauf   NVARCHAR(20)    NULL,
    Ergebnis        NVARCHAR(400)   NULL,
    Fehltage        INT             NULL,
    Neustart        NVARCHAR(20)    NULL,
    PauseBis        NVARCHAR(20)    NULL,
    Notaus          NVARCHAR(20)    NULL,
    Schalter        NVARCHAR(20)    NULL,
    Citrix          NVARCHAR(80)    NULL,
    UpdatesOk       INT             NULL,
    UpdatesFehler   INT             NULL,
    FeldJson        NVARCHAR(MAX)   NULL,
    Abgleich        DATETIME2(0)    NOT NULL
);
GO
IF OBJECT_ID(N'dbo.Verlauf', N'U') IS NULL
CREATE TABLE dbo.Verlauf (
    Tag             DATE            NOT NULL,
    GeraetId        BIGINT          NOT NULL,
    PC              NVARCHAR(64)    NOT NULL,
    Organisation    NVARCHAR(128)   NULL,
    Standort        NVARCHAR(128)   NULL,
    Online          NVARCHAR(40)    NULL,
    Ampel           NVARCHAR(8)     NULL,
    Grund           NVARCHAR(2000)  NULL,
    Windows         NVARCHAR(40)    NULL,
    Build           NVARCHAR(20)    NULL,
    StichtagStatus  NVARCHAR(30)    NULL,
    NeustartWindows BIT             NULL,
    Hersteller      NVARCHAR(80)    NULL,
    Modell          NVARCHAR(120)   NULL,
    Baugleich       NVARCHAR(200)   NULL,
    PatchPilot      NVARCHAR(20)    NULL,
    Meldung         DATETIME2(0)    NULL,
    LetzterLauf     NVARCHAR(20)    NULL,
    LetzterErfolg   NVARCHAR(20)    NULL,
    NaechsterLauf   NVARCHAR(20)    NULL,
    Ergebnis        NVARCHAR(400)   NULL,
    Fehltage        INT             NULL,
    Neustart        NVARCHAR(20)    NULL,
    PauseBis        NVARCHAR(20)    NULL,
    Notaus          NVARCHAR(20)    NULL,
    Schalter        NVARCHAR(20)    NULL,
    Citrix          NVARCHAR(80)    NULL,
    UpdatesOk       INT             NULL,
    UpdatesFehler   INT             NULL,
    FeldJson        NVARCHAR(MAX)   NULL,
    Abgleich        DATETIME2(0)    NOT NULL,
    CONSTRAINT PK_Verlauf PRIMARY KEY (Tag, GeraetId)
);
GO
IF OBJECT_ID(N'dbo.Updates', N'U') IS NULL
CREATE TABLE dbo.Updates (
    GeraetId        BIGINT          NOT NULL,
    PC              NVARCHAR(64)    NOT NULL,
    Schluessel      NVARCHAR(80)    NOT NULL,   -- KB-Nummer (z. B. KB5032190) oder Kennung ohne KB
    Status          NVARCHAR(16)    NOT NULL,   -- installiert / fehlgeschlagen
    ErstGesehen     DATETIME2(0)    NOT NULL,
    ZuletztGesehen  DATETIME2(0)    NOT NULL,
    CONSTRAINT PK_Updates PRIMARY KEY (GeraetId, Schluessel, Status)
);
GO
IF OBJECT_ID(N'dbo.Abgleiche', N'U') IS NULL
CREATE TABLE dbo.Abgleiche (
    Id              BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Abgleiche PRIMARY KEY,
    Start           DATETIME2(0)    NOT NULL,
    Ende            DATETIME2(0)    NULL,
    Ausloeser       NVARCHAR(80)    NULL,
    Benutzer        NVARCHAR(128)   NOT NULL CONSTRAINT DF_Abgleiche_Benutzer DEFAULT (ORIGINAL_LOGIN()),
    Geraete         INT             NULL,
    Ergebnis        NVARCHAR(400)   NULL
);
GO
IF OBJECT_ID(N'dbo.Einstellungen', N'U') IS NULL
CREATE TABLE dbo.Einstellungen (
    Name            NVARCHAR(64)    NOT NULL CONSTRAINT PK_Einstellungen PRIMARY KEY,
    Wert            NVARCHAR(400)   NULL
);
GO
IF OBJECT_ID(N'dbo.Audit', N'U') IS NULL
CREATE TABLE dbo.Audit (
    Id              BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Audit PRIMARY KEY,
    Zeit            DATETIME2(0)    NOT NULL,
    Benutzer        NVARCHAR(128)   NOT NULL,
    VonPC           NVARCHAR(64)    NOT NULL,
    FuerPC          NVARCHAR(64)    NOT NULL,
    Aktion          NVARCHAR(80)    NOT NULL,
    Details         NVARCHAR(1000)  NOT NULL,
    Ergebnis        NVARCHAR(400)   NOT NULL,
    Programm        NVARCHAR(40)    NOT NULL,
    Pruefsumme      CHAR(64)        NOT NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Audit_Zeit')
    CREATE INDEX IX_Audit_Zeit ON dbo.Audit (Zeit);
GO

/* ---------------- Audit: nur ueber diese Prozedur schreiben ---------------- */
CREATE OR ALTER PROCEDURE dbo.AuditEintrag
    @FuerPC   NVARCHAR(64)   = N'',
    @Aktion   NVARCHAR(80),
    @Details  NVARCHAR(1000) = N'',
    @Ergebnis NVARCHAR(400)  = N'',
    @Programm NVARCHAR(40)   = N''
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    BEGIN TRAN;
    DECLARE @r INT;
    EXEC @r = sp_getapplock @Resource = N'PPB_Audit', @LockMode = N'Exclusive', @LockOwner = N'Transaction', @LockTimeout = 10000;
    IF @r < 0 THROW 50001, N'Audit-Protokoll gerade gesperrt, bitte erneut versuchen.', 1;
    DECLARE @prev CHAR(64) = ISNULL((SELECT TOP (1) Pruefsumme FROM dbo.Audit ORDER BY Id DESC), REPLICATE('0', 64));
    DECLARE @z DATETIME2(0) = SYSDATETIME();
    DECLARE @u NVARCHAR(128) = ORIGINAL_LOGIN();
    DECLARE @h NVARCHAR(64) = LEFT(ISNULL(HOST_NAME(), N''), 64);
    DECLARE @f NVARCHAR(64) = ISNULL(@FuerPC, N''), @a NVARCHAR(80) = ISNULL(@Aktion, N''), @d NVARCHAR(1000) = ISNULL(@Details, N''),
            @e NVARCHAR(400) = ISNULL(@Ergebnis, N''), @p NVARCHAR(40) = ISNULL(@Programm, N'');
    -- Kette: Pruefsumme der Vorzeile | Zeit | Benutzer | von | fuer | Aktion | Details | Ergebnis | Programm (UTF-16, SHA-256)
    DECLARE @s NVARCHAR(MAX) = CONCAT(CAST(@prev AS NVARCHAR(64)), N'|', CONVERT(NVARCHAR(19), @z, 120), N'|', @u, N'|', @h, N'|', @f, N'|', @a, N'|', @d, N'|', @e, N'|', @p);
    DECLARE @sum CHAR(64) = LOWER(CONVERT(CHAR(64), HASHBYTES('SHA2_256', @s), 2));
    INSERT dbo.Audit (Zeit, Benutzer, VonPC, FuerPC, Aktion, Details, Ergebnis, Programm, Pruefsumme)
    VALUES (@z, @u, @h, @f, @a, @d, @e, @p, @sum);
    COMMIT;
    SELECT CAST(SCOPE_IDENTITY() AS BIGINT) AS Id;
END
GO
CREATE OR ALTER PROCEDURE dbo.AuditAufraeumen
    @Jahre INT = 5
AS
BEGIN
    SET NOCOUNT ON;
    IF @Jahre < 5 SET @Jahre = 5;   -- nie kuerzer als 5 Jahre (Buddy 27.11.)
    DELETE dbo.Audit WHERE Zeit < DATEADD(YEAR, -@Jahre, SYSDATETIME());
    SELECT @@ROWCOUNT AS Geloescht;
END
GO
CREATE OR ALTER TRIGGER dbo.Audit_KeinAendern ON dbo.Audit INSTEAD OF UPDATE
AS
BEGIN
    THROW 50010, N'Audit-Eintraege duerfen nicht geaendert werden.', 1;
END
GO
CREATE OR ALTER TRIGGER dbo.Audit_LoeschenNurAlt ON dbo.Audit AFTER DELETE
AS
BEGIN
    IF EXISTS (SELECT 1 FROM deleted WHERE Zeit >= DATEADD(YEAR, -5, SYSDATETIME()))
    BEGIN
        ROLLBACK;
        THROW 50011, N'Audit-Eintraege juenger als 5 Jahre duerfen nicht geloescht werden.', 1;
    END
END
GO

/* ---------------- Sichten fuer Berichte (Excel, Power BI, ODBC) ---------------- */
CREATE OR ALTER VIEW dbo.v_Updatestand AS
SELECT PC, Organisation, Standort, Ampel, Grund, Online, Windows, Build, StichtagStatus, NeustartWindows,
       Hersteller, Modell, Baugleich, PatchPilot, Meldung, LetzterLauf, LetzterErfolg, NaechsterLauf, Ergebnis,
       Fehltage, Neustart, PauseBis, Notaus, Schalter, Citrix, UpdatesOk, UpdatesFehler, Abgleich, GeraetId
FROM dbo.Geraete;
GO
CREATE OR ALTER VIEW dbo.v_Auffaellig AS
SELECT PC, Standort, Ampel, Grund, Windows, PatchPilot, LetzterLauf, Ergebnis, Fehltage, Neustart, Meldung, Abgleich
FROM dbo.Geraete WHERE Ampel IN (N'Rot', N'Gelb', N'Grau');
GO
CREATE OR ALTER VIEW dbo.v_NeustartOffen AS
SELECT PC, Standort, Neustart, NeustartWindows, LetzterLauf, Meldung FROM dbo.Geraete
WHERE Neustart LIKE N'ja%' OR NeustartWindows = 1;
GO
CREATE OR ALTER VIEW dbo.v_UnterStichtag AS
SELECT PC, Standort, Windows, Build, StichtagStatus, PatchPilot, LetzterErfolg, Meldung FROM dbo.Geraete
WHERE StichtagStatus = N'UNTER_STICHTAG';
GO
CREATE OR ALTER VIEW dbo.v_Updates AS
SELECT u.PC, u.Schluessel, u.Status, u.ErstGesehen, u.ZuletztGesehen, g.Standort, u.GeraetId
FROM dbo.Updates u LEFT JOIN dbo.Geraete g ON g.GeraetId = u.GeraetId;
GO
CREATE OR ALTER VIEW dbo.v_Verlauf AS
SELECT Tag, PC, Standort, Ampel, Grund, Windows, Build, StichtagStatus, PatchPilot, LetzterLauf, Ergebnis, Fehltage,
       Neustart, Notaus, UpdatesOk, UpdatesFehler, GeraetId
FROM dbo.Verlauf;
GO
/* Alles aus dem Status-quo-Scan als Name/Wert (Buddy 26.11.: alles reportfaehig) */
CREATE OR ALTER VIEW dbo.v_Feld AS
SELECT g.PC, g.GeraetId, j.[key] AS Feld, j.[value] AS Wert
FROM dbo.Geraete g CROSS APPLY OPENJSON(g.FeldJson) j
WHERE ISJSON(g.FeldJson) = 1 AND j.[key] <> N'pp';
GO
CREATE OR ALTER VIEW dbo.v_FeldPatchPilot AS
SELECT g.PC, g.GeraetId, j.[key] AS Feld, j.[value] AS Wert
FROM dbo.Geraete g CROSS APPLY OPENJSON(g.FeldJson, N'$.pp') j
WHERE ISJSON(g.FeldJson) = 1;
GO
CREATE OR ALTER VIEW dbo.v_Audit AS
SELECT Id, Zeit, Benutzer, VonPC, FuerPC, Aktion, Details, Ergebnis, Programm, Pruefsumme FROM dbo.Audit;
GO

/* ---------------- Rollen und Rechte ---------------- */
IF DATABASE_PRINCIPAL_ID(N'PPB_Lesen') IS NULL CREATE ROLE PPB_Lesen;
IF DATABASE_PRINCIPAL_ID(N'PPB_Konsole') IS NULL CREATE ROLE PPB_Konsole;
IF DATABASE_PRINCIPAL_ID(N'PPB_Abgleich') IS NULL CREATE ROLE PPB_Abgleich;
GO
GRANT SELECT ON SCHEMA::dbo TO PPB_Lesen;
GRANT SELECT ON SCHEMA::dbo TO PPB_Konsole;
GRANT EXECUTE ON dbo.AuditEintrag TO PPB_Konsole;
GRANT SELECT ON SCHEMA::dbo TO PPB_Abgleich;
GRANT INSERT, UPDATE, DELETE ON dbo.Geraete TO PPB_Abgleich;
GRANT INSERT, UPDATE, DELETE ON dbo.Verlauf TO PPB_Abgleich;
GRANT INSERT, UPDATE, DELETE ON dbo.Updates TO PPB_Abgleich;
GRANT INSERT, UPDATE ON dbo.Abgleiche TO PPB_Abgleich;
GRANT DELETE ON dbo.Abgleiche TO PPB_Abgleich;
GRANT INSERT, UPDATE ON dbo.Einstellungen TO PPB_Abgleich;
GRANT EXECUTE ON dbo.AuditEintrag TO PPB_Abgleich;
GRANT EXECUTE ON dbo.AuditAufraeumen TO PPB_Abgleich;
DENY INSERT, UPDATE, DELETE ON dbo.Audit TO PPB_Lesen;
DENY INSERT, UPDATE, DELETE ON dbo.Audit TO PPB_Konsole;
DENY INSERT, UPDATE, DELETE ON dbo.Audit TO PPB_Abgleich;
GO
IF NOT EXISTS (SELECT 1 FROM dbo.Einstellungen WHERE Name = N'AuditDateiBisId')
    INSERT dbo.Einstellungen (Name, Wert) VALUES (N'AuditDateiBisId', N'0');
IF NOT EXISTS (SELECT 1 FROM dbo.Einstellungen WHERE Name = N'Schema')
    INSERT dbo.Einstellungen (Name, Wert) VALUES (N'Schema', N'1.0');
GO
