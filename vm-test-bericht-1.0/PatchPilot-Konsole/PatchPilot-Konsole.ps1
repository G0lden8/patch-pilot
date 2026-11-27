#requires -Version 5.1
<#
=====================================================================
PatchPilot-Konsole  (Patch Pilot Konsole 0.3.0, lesen + Notaus + Audit)
=====================================================================
ZWECK
  Fenster mit der Uebersicht aller Windows-PCs aus NinjaOne: Ampel, Patch-Pilot-Version,
  Windows-Stand, Abgleich baugleicher PCs, letzter/naechster Lauf, Ergebnis, Fehltage, Neustart,
  Pause, Notaus, Schalter, Citrix, Sonderfaelle und Fehlerauszug.
  Ab 0.2.0 liest sie nur das vorhandene Feld updateStatusQuoData (Patch Pilot ab 0.20.2 schreibt es
  selbst, aeltere PCs der Collector). Die Uebersicht aendert nichts (API-Scope "Monitoring").
  Aktionen: Notaus fuer den gewaehlten PC, Jetzt abgleichen (Bericht-Datenbank), Notaus-Anmeldung neu.
START
  Konsole-Starten.bat (Doppelklick). Keine Administratorrechte noetig; Aktionen fragen per UAC.
  Beim ersten Start: Instanz, Client-ID und Client-Secret eingeben (siehe Anleitung).
AMPEL
  Rot   ab 5 Fehltagen oder IT-Meldung 1000/1001/1003/1004 in den letzten 8 Tagen
  Gelb  Neustart ausstehend, 1-4 Fehltage, Notaus in den letzten 8 Tagen, Meldung aelter als 8 Tage,
        Funktionsupdate von Microsoft zurueckgehalten, Citrix-Problem, Fehler im Log, Windows unter Stichtag
  Grau  keine Meldung, oder nur Collector-Daten (Patch Pilot vor 0.20.2)
  Gruen alles in Ordnung
NOTAUS (ab 0.2.0, Buddy 24.11.; ab 0.3.0 mit UAC und gespeicherter Anmeldung)
  Startet auf dem gewaehlten PC das NinjaOne-Skript Notaus-PatchPilot (stoppt den laufenden
  Updatelauf einmalig, weiter am naechsten Patch-Freitag). Nur nach Rueckfrage mit PC-Namen und UAC.
  Ausgefuehrt von Konsole-Aktion.ps1 (Administratorrechte, NinjaOne-Anmeldung einmal im Browser).
AUDIT (ab 0.3.0, Buddy 26./27.11.)
  Jede Aktion (Start/Ende der Konsole, CSV-Export, Zugang, Feldnamen, Notaus, Abgleich, Anmeldung)
  steht in der Bericht-Datenbank (dbo.Audit, Benutzer + Zeit setzt der SQL Server) und als Kopie im
  Ereignisprotokoll. Ist die Datenbank nicht erreichbar, steht sie nur im Ereignisprotokoll.
  Reines Ansehen und Aktualisieren wird nicht protokolliert (Buddy 27.11.).
VORAUSSETZUNGEN
  Windows 10/11, PowerShell 5.1 (Bordmittel), Internet zur NinjaOne-Instanz.
=====================================================================
#>
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
. (Join-Path $PSScriptRoot 'Konsole-Daten.ps1')
. (Join-Path $PSScriptRoot 'Bericht-Daten.ps1')     # ab 0.3.0: Audit (gleiche Datei wie Patch Pilot Bericht)
trap { [void][Windows.MessageBox]::Show(('Unerwarteter Fehler: ' + $_.Exception.Message), 'Patch Pilot Konsole', 'OK', 'Error'); exit 1 }   # Fenster ist versteckt gestartet: Fehler sichtbar machen

function Show-PPKError([string]$Text) { [void][Windows.MessageBox]::Show($Text, 'Patch Pilot Konsole', 'OK', 'Error') }

# ---------------- Zugang-Fenster ----------------
function Show-PPKAccessDialog($Owner) {
    [xml]$x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NinjaOne-Zugang (nur lesen)" Width="460" SizeToContent="Height" WindowStartupLocation="CenterOwner" ResizeMode="NoResize">
  <StackPanel Margin="14">
    <TextBlock TextWrapping="Wrap" Margin="0,0,0,10">API-Zugang mit Scope "Monitoring" (nur lesen). Das Secret wird verschluesselt nur fuer Ihr Windows-Konto auf diesem PC gespeichert.</TextBlock>
    <TextBlock Text="Instanz (z. B. eu.ninjarmm.com)"/>
    <ComboBox Name="Inst" IsEditable="True" Margin="0,2,0,8">
      <ComboBoxItem>eu.ninjarmm.com</ComboBoxItem><ComboBoxItem>app.ninjarmm.com</ComboBoxItem>
      <ComboBoxItem>ca.ninjarmm.com</ComboBoxItem><ComboBoxItem>oc.ninjarmm.com</ComboBoxItem><ComboBoxItem>us2.ninjarmm.com</ComboBoxItem>
    </ComboBox>
    <TextBlock Text="Client-ID"/><TextBox Name="Cid" Margin="0,2,0,8"/>
    <TextBlock Text="Client-Secret"/><PasswordBox Name="Sec" Margin="0,2,0,12"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
      <Button Name="Ok" Content="Speichern" Width="90" Margin="0,0,8,0" IsDefault="True"/>
      <Button Name="Cancel" Content="Abbrechen" Width="90" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
    $w = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $x))
    if ($Owner) { $w.Owner = $Owner }
    $old = Read-PPKAccess
    if ($old) { $w.FindName('Inst').Text = $old.Instance; $w.FindName('Cid').Text = $old.Cred.UserName } else { $w.FindName('Inst').Text = 'eu.ninjarmm.com' }
    $w.FindName('Ok').Add_Click({
        $i = $w.FindName('Inst').Text; $c = $w.FindName('Cid').Text; $s = $w.FindName('Sec').SecurePassword
        if (-not $i.Trim() -or -not $c.Trim() -or $s.Length -eq 0) { Show-PPKError 'Bitte alle drei Felder ausfuellen.'; return }
        Save-PPKAccess $i $c $s
        $w.DialogResult = $true
    })
    return [bool]$w.ShowDialog()
}

# ---------------- Ab 0.3.0: Aktionen nur mit UAC, jede Aktion im Audit (Buddy 25.-27.11.) ----------------
$script:Conn = Get-PPKAuditConn
$script:Prog = 'Konsole ' + $script:PPKVersion
function Write-PPKAudit([string]$Pc, [string]$Was, [string]$Details, [string]$Erg) {
    $ok = Write-PPBAudit $script:Conn $Pc $Was $Details $Erg $script:Prog
    if (-not $ok -and -not $script:AuditWarned) { $script:AuditWarned = $true; Show-PPKError "Audit-Datenbank nicht erreichbar.`n`nDie Aktion steht im Windows-Ereignisprotokoll (Anwendung, Quelle PatchPilot-Bericht). Bitte Patch Pilot Bericht pruefen." }
}
$script:ActionTexts = @{ 0 = 'ok'; 2 = 'Anmeldung bei NinjaOne fehlgeschlagen oder abgebrochen'; 3 = 'keine Berechtigung (App braucht Scope Verwalten, Ihr NinjaOne-Konto das Recht, Skripte auszufuehren)'; 4 = 'Skript Notaus-PatchPilot oder PC nicht gefunden'; 5 = 'PC laut NinjaOne aus, nichts gestartet'; 6 = 'Fehler (Details im Aktionsfenster und im Audit)'; 7 = 'Aufgabe PatchPilot-Bericht-Abgleich fehlt (Bericht-Einrichten.ps1 ausfuehren)'; 10 = 'ohne Administratorrechte gestartet' }
# Startet Konsole-Aktion.ps1 mit UAC und wartet. Rueckgabe: Exitcode, -1 = UAC abgelehnt
function Invoke-PPKElevated([string]$Aktion, [long]$Id, [string]$Pc, [string]$Instanz) {
    $a = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -Aktion {1} -GeraetId {2} -PC "{3}" -Instanz "{4}"' -f (Join-Path $PSScriptRoot 'Konsole-Aktion.ps1'), $Aktion, $Id, ($Pc -replace '"', ''), ($Instanz -replace '"', '')
    try { $p = Start-Process powershell.exe -ArgumentList $a -Verb RunAs -PassThru -Wait; return [int]$p.ExitCode } catch { return -1 }
}
function Invoke-PPKNotaus {
    $r = $ui.Grid.SelectedItem; if (-not $r) { return }
    $acc = Read-PPKAccess; if (-not $acc) { Show-PPKError 'Bitte zuerst den Lese-Zugang eintragen (Knopf Zugang).'; return }
    if ($r.Offline) {
        Write-PPKAudit $r.PC 'Notaus' '' 'nicht gestartet: PC laut NinjaOne aus'
        Show-PPKError ("$($r.PC) ist laut NinjaOne aus ($($r.Online)).`n`nNinjaOne fuehrt das Skript nicht nach, wenn der PC spaeter angeht. Notaus wurde nicht gestartet.")
        return
    }
    $q = "Notaus fuer $($r.PC) starten?`n`nDer laufende Patch-Pilot-Updatelauf wird gestoppt, ein geplanter Neustart abgebrochen. Weiter geht es am naechsten Patch-Freitag.`nGeht nur ab Patch Pilot 0.10.24 / 0.20.2 (dieser PC: $(if ($r.PatchPilot) { $r.PatchPilot } else { 'unbekannt' })).`n`nAls Naechstes fragt Windows nach Administratorrechten (UAC)."
    if ([Windows.MessageBox]::Show($q, 'Patch Pilot Konsole - Notaus', 'YesNo', 'Warning') -ne 'Yes') { return }
    $win.Cursor = [Windows.Input.Cursors]::Wait
    try {
        Set-PPKStatus "Notaus fuer $($r.PC): Fenster mit Administratorrechten ..."
        $code = Invoke-PPKElevated 'Notaus' $r.Id $r.PC $acc.Instance
        if ($code -eq -1) { Write-PPKAudit $r.PC 'Notaus' '' 'abgebrochen: UAC abgelehnt'; Set-PPKStatus 'Notaus abgebrochen (UAC abgelehnt).'; return }
        $t = $script:ActionTexts[$code]; if (-not $t) { $t = "Exitcode $code" }
        if ($code -eq 0) {
            Set-PPKStatus "Notaus fuer $($r.PC) an NinjaOne uebergeben. Ergebnis im NinjaOne-Aktivitaetsprotokoll, hier nach 'Aktualisieren' (Spalte Notaus)."
            [void][Windows.MessageBox]::Show("Notaus fuer $($r.PC) wurde an NinjaOne uebergeben.`n`nDas Ergebnis steht in NinjaOne im Aktivitaetsprotokoll des PCs. In der Konsole erscheint es nach 'Aktualisieren' in der Spalte Notaus (in 1-3 Minuten).", 'Patch Pilot Konsole', 'OK', 'Information')
        } else { Set-PPKStatus ('Notaus nicht gestartet: ' + $t); Show-PPKError ("Notaus fuer $($r.PC) nicht gestartet.`n`n" + $t) }
    } finally { $win.Cursor = $null }
}
function Invoke-PPKSync {
    if ([Windows.MessageBox]::Show("Abgleich mit der Bericht-Datenbank jetzt starten?`n`nAls Naechstes fragt Windows nach Administratorrechten (UAC).", 'Patch Pilot Konsole', 'YesNo', 'Question') -ne 'Yes') { return }
    $acc = Read-PPKAccess; $inst = $(if ($acc) { $acc.Instance } else { 'eu.ninjarmm.com' })
    $code = Invoke-PPKElevated 'Abgleich' 0 '' $inst
    if ($code -eq -1) { Write-PPKAudit '' 'Abgleich angestossen' '' 'abgebrochen: UAC abgelehnt'; Set-PPKStatus 'Abgleich abgebrochen (UAC abgelehnt).'; return }
    if ($code -eq 0) { Set-PPKStatus 'Abgleich laeuft im Hintergrund (meist 1-3 Minuten). Ergebnis: Datenbank PatchPilot, Tabelle Abgleiche.' }
    else { $t = $script:ActionTexts[$code]; if (-not $t) { $t = "Exitcode $code" }; Show-PPKError ('Abgleich nicht gestartet: ' + $t) }
}
function Invoke-PPKLoginNew {
    if ([Windows.MessageBox]::Show("Gespeicherte NinjaOne-Anmeldung fuer den Notaus loeschen und neu im Browser anmelden?`n`nAls Naechstes fragt Windows nach Administratorrechten (UAC).", 'Patch Pilot Konsole', 'YesNo', 'Question') -ne 'Yes') { return }
    $acc = Read-PPKAccess; $inst = $(if ($acc) { $acc.Instance } else { 'eu.ninjarmm.com' })
    $code = Invoke-PPKElevated 'AnmeldungNeu' 0 '' $inst
    if ($code -eq -1) { Write-PPKAudit '' 'Notaus-Anmeldung neu' '' 'abgebrochen: UAC abgelehnt'; return }
    Set-PPKStatus $(if ($code -eq 0) { 'Neue Notaus-Anmeldung gespeichert.' } else { 'Notaus-Anmeldung: ' + $script:ActionTexts[$code] })
}

# ---------------- Hauptfenster ----------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Patch Pilot Konsole" Width="1400" Height="800" WindowStartupLocation="CenterScreen">
  <DockPanel Margin="8">
    <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="0,0,0,6">
      <TextBlock Text="Suche:" VerticalAlignment="Center" Margin="0,0,4,0"/>
      <TextBox Name="Search" Width="160" Margin="0,0,12,0"/>
      <TextBlock Text="Standort:" VerticalAlignment="Center" Margin="0,0,4,0"/>
      <ComboBox Name="Loc" Width="200" Margin="0,0,12,0"/>
      <CheckBox Name="OnlyBad" Content="nur Auffaellige (Rot/Gelb/Grau)" VerticalAlignment="Center" Margin="0,0,12,0"/>
      <Button Name="Refresh" Content="Aktualisieren" Width="100" Margin="0,0,6,0"/>
      <Button Name="Csv" Content="CSV-Export" Width="90" Margin="0,0,6,0"/>
      <Button Name="Access" Content="Zugang" Width="70" Margin="0,0,6,0"/>
      <Button Name="Diag" Content="Feldnamen pruefen" Width="120" Margin="0,0,18,0"/>
      <Button Name="Sync" Content="Jetzt abgleichen" Width="110" Margin="0,0,6,0"/>
      <Button Name="Login" Content="Notaus-Anmeldung neu" Width="140" Margin="0,0,18,0"/>
      <Button Name="Notaus" Content="Notaus fuer gewaehlten PC" Width="170" IsEnabled="False" Foreground="DarkRed" FontWeight="Bold"/>
    </StackPanel>
    <TextBlock DockPanel.Dock="Top" Name="Summary" FontWeight="Bold" Margin="0,0,0,6" TextWrapping="Wrap"/>
    <TextBlock DockPanel.Dock="Bottom" Name="Status" Margin="0,6,0,0" Foreground="Gray"/>
    <Grid DockPanel.Dock="Bottom" Height="200" Margin="0,6,0,0">
      <TextBox Name="Detail" IsReadOnly="True" FontFamily="Consolas" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" TextWrapping="NoWrap"/>
    </Grid>
    <DataGrid Name="Grid" AutoGenerateColumns="False" IsReadOnly="True" CanUserSortColumns="True" SelectionMode="Single" HeadersVisibility="Column" AlternatingRowBackground="#F4F6F8">
      <DataGrid.RowStyle>
        <Style TargetType="DataGridRow">
          <Style.Triggers>
            <DataTrigger Binding="{Binding Ampel}" Value="Rot"><Setter Property="Background" Value="#F8D7DA"/></DataTrigger>
            <DataTrigger Binding="{Binding Ampel}" Value="Gelb"><Setter Property="Background" Value="#FFF3CD"/></DataTrigger>
            <DataTrigger Binding="{Binding Ampel}" Value="Grau"><Setter Property="Background" Value="#E9ECEF"/></DataTrigger>
          </Style.Triggers>
        </Style>
      </DataGrid.RowStyle>
      <DataGrid.Columns>
        <DataGridTextColumn Header="Ampel" Binding="{Binding Ampel}"/>
        <DataGridTextColumn Header="PC" Binding="{Binding PC}"/>
        <DataGridTextColumn Header="Standort" Binding="{Binding Standort}"/>
        <DataGridTextColumn Header="Online" Binding="{Binding Online}"/>
        <DataGridTextColumn Header="Windows" Binding="{Binding Windows}"/>
        <DataGridTextColumn Header="Modell" Binding="{Binding Modell}"/>
        <DataGridTextColumn Header="Baugleich" Binding="{Binding Baugleich}"/>
        <DataGridTextColumn Header="Patch Pilot" Binding="{Binding PatchPilot}"/>
        <DataGridTextColumn Header="Letzter Lauf" Binding="{Binding LetzterLauf}"/>
        <DataGridTextColumn Header="Naechster Lauf" Binding="{Binding NaechsterLauf}"/>
        <DataGridTextColumn Header="Fehltage" Binding="{Binding Fehltage}"/>
        <DataGridTextColumn Header="Neustart" Binding="{Binding Neustart}"/>
        <DataGridTextColumn Header="Pause bis" Binding="{Binding PauseBis}"/>
        <DataGridTextColumn Header="Notaus" Binding="{Binding Notaus}"/>
        <DataGridTextColumn Header="Grund" Binding="{Binding Grund}"/>
        <DataGridTextColumn Header="Ergebnis" Binding="{Binding Ergebnis}" Width="300"/>
        <DataGridTextColumn Header="Schalter" Binding="{Binding Schalter}"/>
        <DataGridTextColumn Header="Citrix" Binding="{Binding Citrix}"/>
        <DataGridTextColumn Header="Meldung" Binding="{Binding Meldung}"/>
        <DataGridTextColumn Header="Organisation" Binding="{Binding Organisation}"/>
      </DataGrid.Columns>
    </DataGrid>
  </DockPanel>
</Window>
'@
$win = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
$ui = @{}; foreach ($n in 'Search','Loc','OnlyBad','Refresh','Csv','Access','Diag','Sync','Login','Notaus','Summary','Status','Detail','Grid') { $ui[$n] = $win.FindName($n) }
$win.Title = "Patch Pilot Konsole $script:PPKVersion"
$script:Rows = @()
$AllLoc = '(alle Standorte)'

function Set-PPKStatus([string]$t) {
    $ui.Status.Text = $t
    $win.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::Background)   # Text sofort zeigen
}
function Update-PPKView {
    $q = $ui.Search.Text.Trim(); $loc = [string]$ui.Loc.SelectedItem; $bad = [bool]$ui.OnlyBad.IsChecked
    $v = @($script:Rows | Where-Object {
        (-not $q -or $_.PC -like "*$q*" -or $_.Grund -like "*$q*" -or $_.PatchPilot -like "*$q*" -or $_.Windows -like "*$q*" -or $_.Modell -like "*$q*" -or $_.Baugleich -like "*$q*") -and
        (-not $loc -or $loc -eq $AllLoc -or $_.Standort -eq $loc) -and
        (-not $bad -or $_.Ampel -ne 'Gruen')
    })
    $ui.Grid.ItemsSource = $v
    $ui.Summary.Text = (Get-PPKSummary $v)
}
function Invoke-PPKRefresh {
    $acc = Read-PPKAccess
    if (-not $acc) { if (-not (Show-PPKAccessDialog $win)) { Set-PPKStatus 'Kein Zugang gespeichert.'; return }; $acc = Read-PPKAccess }
    $win.Cursor = [Windows.Input.Cursors]::Wait
    try {
        Set-PPKStatus 'Anmelden bei NinjaOne ...'; [void](Get-PPKToken $acc)
        Set-PPKStatus 'Geraete laden ...';        $dev = Get-PPKDevices $acc
        Set-PPKStatus 'Patch-Pilot-Felder laden ...'; $fld = Get-PPKFieldValues $acc
        Set-PPKStatus 'Namen laden ...';          $org = Get-PPKNames $acc 'organizations'; $loc = Get-PPKNames $acc 'locations'
        $script:Rows = Merge-PPKRows $dev $fld $org $loc (Get-Date)
        $sel = [string]$ui.Loc.SelectedItem
        $ui.Loc.Items.Clear(); [void]$ui.Loc.Items.Add($AllLoc)
        foreach ($l in ($script:Rows | ForEach-Object { $_.Standort } | Where-Object { $_ } | Sort-Object -Unique)) { [void]$ui.Loc.Items.Add($l) }
        $ui.Loc.SelectedItem = $(if ($sel -and $ui.Loc.Items.Contains($sel)) { $sel } else { $AllLoc })
        Update-PPKView
        Set-PPKStatus ("Stand: {0} | {1} Geraete aus NinjaOne gelesen" -f (Get-Date).ToString('dd.MM.yyyy HH:mm'), @($dev).Count)
    } catch {
        $t = Get-PPKErrorText $_
        Set-PPKStatus ('Fehler: ' + $t); Show-PPKError ("Daten konnten nicht geladen werden.`n`n" + $t)
    } finally { $win.Cursor = $null }
}

$ui.Refresh.Add_Click({ Invoke-PPKRefresh })
$ui.Notaus.Add_Click({ Invoke-PPKNotaus })
$ui.Sync.Add_Click({ Invoke-PPKSync })
$ui.Login.Add_Click({ Invoke-PPKLoginNew })
$ui.Search.Add_TextChanged({ Update-PPKView })
$ui.Loc.Add_SelectionChanged({ Update-PPKView })
$ui.OnlyBad.Add_Click({ Update-PPKView })
$ui.Access.Add_Click({ if (Show-PPKAccessDialog $win) { Write-PPKAudit '' 'Lese-Zugang geaendert' ('Instanz ' + (Read-PPKAccess).Instance) 'gespeichert'; Invoke-PPKRefresh } })
$ui.Grid.Add_SelectionChanged({
    $r = $ui.Grid.SelectedItem
    if ($r) { $ui.Detail.Text = "$($r.PC) | $($r.Grund)`r`n" + $(if ($r.Baugleich) { "Baugleich: $($r.Baugleich)`r`n" } else { '' }) + "`r`n" + $r.Detail; $ui.Notaus.IsEnabled = $true } else { $ui.Detail.Text = ''; $ui.Notaus.IsEnabled = $false }
})
$ui.Csv.Add_Click({
    $d = New-Object Microsoft.Win32.SaveFileDialog
    $d.Filter = 'CSV (Excel)|*.csv'; $d.FileName = 'PatchPilot-Status_' + (Get-Date -Format 'yyyy-MM-dd') + '.csv'
    if ($d.ShowDialog()) {
        try { $n = @($ui.Grid.ItemsSource).Count; Export-PPKCsv @($ui.Grid.ItemsSource) $d.FileName; Write-PPKAudit '' 'CSV-Export' ("$n PCs nach " + $d.FileName) 'ok'; Set-PPKStatus ('CSV gespeichert: ' + $d.FileName) }
        catch { Write-PPKAudit '' 'CSV-Export' $d.FileName ('FEHLER: ' + $_.Exception.Message); Show-PPKError ('CSV nicht gespeichert: ' + $_.Exception.Message) }
    }
})
$ui.Diag.Add_Click({
    $acc = Read-PPKAccess; if (-not $acc) { Show-PPKError 'Bitte zuerst den Zugang eintragen.'; return }
    $f = Join-Path $script:PPKDir 'Feldnamen.txt'
    try { Write-PPKFieldNames $acc $f; Write-PPKAudit '' 'Feldnamen pruefen' $f 'ok'; Set-PPKStatus ('Feldnamen gespeichert: ' + $f); Start-Process notepad.exe $f } catch { Write-PPKAudit '' 'Feldnamen pruefen' '' ('FEHLER: ' + (Get-PPKErrorText $_)); Show-PPKError ("Pruefung fehlgeschlagen.`n`n" + (Get-PPKErrorText $_)) }
})
$win.Add_ContentRendered({ Write-PPKAudit '' 'Konsole gestartet' ('Version ' + $script:PPKVersion) 'ok'; Invoke-PPKRefresh })
$win.Add_Closed({ Write-PPKAudit '' 'Konsole beendet' '' 'ok' })
[void]$win.ShowDialog()
