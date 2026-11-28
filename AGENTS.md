# AGENTS.md — Arbeitsregeln für AI-Sessions

Zuerst [`README.md`](./README.md) lesen (Was / Wo / Architektur).  
Diese Datei ergänzt **operative Regeln**, die man nicht aus dem Code raten soll.

## Harte Grenzen

1. Nur in `/Users/gabriel/Menu 2FA` arbeiten. **Nie** Menu Launcher überschreiben.
2. Keine echten TOTP-Secrets, Recovery-Codes oder `.env` committen.
3. Keine Screenshots/Videos erfinden — Medien liefert der Mensch.
4. Marketing/Privacy: Standard **UserDefaults / App Group (`authItems`)**; mit Pro+iCloud auch Ubiquitous KV — in Privacy/Website ehrlich halten. Widgets lesen dieselben lokalen Tokens.
5. Nach Strukturänderungen: `README.md` und diese Datei aktualisieren.

## Was die App tun muss (Nicht-Regression)

### Menüleiste

- Idle: SF Symbol `lock.fill` (Template).
- Linksklick → Codes-Panel (auch ohne Konten): Ohne Konten mittig ein **Hinzufügen**-Button (kein „Keine Konten“-Text). Suche filtert Name, Benutzername und Notizen — **nicht** die URL (debounced, `searchHaystack`). Zeile zeigt Icon, Name und Chevron (kein Token/Code in der Liste); Hover-Highlight nur bei Mouse-over, keine dauerhafte Selektion-Markierung; die Trennlinie direkt darüber und darunter ist dabei ausgeblendet. Bei gültigem Token ersetzt der Countdown-Ring das Icon, solange die Maus über der Zeile ist; ohne Token bleibt das Icon. Beim Hover erscheint außerdem das Copy-Icon (`doc.on.doc` → kurz Checkmark). Liste ohne grauen Inset-Hintergrund (`LazyVStack` + Icon-Cache); Panel-Höhe bei Liste ohne `sizeThatFits` über alle Zeilen. Falls eine URL gesetzt ist, erscheint der Öffnen-Pfeil nur bei Mouse-over. Klick auf die Zeile öffnet das Konto. Der Öffnen-Pfeil öffnet die URL. Das Panel bleibt danach offen. Rechtsklick oder Control-Klick auf eine Zeile öffnet ein Menü: **Benutzername kopieren**, **Code kopieren**, **Passwort kopieren**, **Seite öffnen** (nur mit URL), **Bearbeiten**, **Löschen**. Kopieren ist deaktiviert, wenn der Wert fehlt. Löschen fragt zuerst im Dialog. Das Panel bleibt offen.
- Geöffnetes Konto im Panel: runder Pfeil links, rundes Stift-Icon rechts (gleicher Kreis wie Zurück, `+` und Menü) öffnet Bearbeiten im selben Panel. Darunter Icon, Name; **Code** nur wenn ein gültiges Token gesetzt ist (Klick kopiert, Countdown-Ring neben „Code“); Benutzername falls vorhanden (Klick kopiert), Passwort nur als Punkte (Klick kopiert; Klartext nur im Bearbeiten), URL falls vorhanden, Notizen falls vorhanden. Benutzername, Passwort und Notizen stehen nicht in der Liste. Im Bearbeiten-Modus oben rechts nur runder Mülleimer (**Löschen**), gleicher Kreis-Stil wie Zurück/`+`/Menü — kein Speichern-Button; Änderungen werden automatisch gesichert (kurz entprellt). Löschen erst nach Bestätigung im Dialog. Der Pfeil oder Escape verlässt das Bearbeiten ohne Verwerfen-Dialog (bereits gespeichert). Schließen merkt sich die Stelle.
- Oben: runde Lupe öffnet die Suche über die ganze Breite und blendet Lupe, `+` und Menü aus. Das `x` im Feld leert die Suche und blendet sie wieder aus. `+` öffnet das Hinzufügen im selben Panel. Das Einstellungsfenster bleibt zu. Das runde Menü-Icon öffnet das Kontextmenü.
- Editor im Panel: Bild (Choose/Remove + Drop), optional Emoji, optional URL (Favicon), Titel, Token, Benutzername, Passwort, Notizen. Alle Eingabefelder sind sichtbar, keines hat einen Placeholder oder Beispieltext, und keines ist beim Öffnen aktiv. Ein Feld wird erst aktiv, wenn man hineinklickt. Klick außerhalb beendet die Eingabe. Token ist optional (leer = nur Passwort/Login), sonst Base32 oder `otpauth://`. QR-Import als Icon ohne Menüpfeil rechts im Token-Feld (Kamera, Bilddatei oder Fadenkreuz); der Bereich wird beim Loslassen übernommen, ohne Zwischenfenster.
- **Keep Open** im Kontextmenü: an → Panel schließt nicht bei Klick daneben oder nach dem Kopieren, bleibt sichtbar, blockiert aber keine anderen Apps oder Fenster. Escape (aus der Liste) oder erneuter Klick auf das Schloss schließt es.
- Suchfeld: Text markieren, Cmd+A wählt alles. Cmd+A, Kopieren, Ausschneiden und Einfügen lösen keinen Fehlton aus.
- Cmd+, öffnet die Einstellungen ohne Fehlton. Das Codes-Panel geht dabei zu. Das Einstellungsfenster ist ein normales Fenster (nicht über anderen Apps).
- Erfolgreiches Copy → kurz Checkmark in der Menüleiste und am Copy-Icon. Das Panel bleibt offen.
- App Lock an → vor Codes-Panel und Settings `LocalAuthentication` (`deviceOwnerAuthentication`). In General legt **Ask again** fest, wie lange danach keine neue Anmeldung nötig ist: sofort, oder eine Anzahl Minuten, Stunden, Tage oder Wochen. Die Frist gilt auch nach dem Beenden der App.
- Rechtsklick / Control-Klick → Kontext: Settings, Require Authentication, Launch at Login, Keep Open — Trennlinie — Support, More Apps — Trennlinie — Quit.
- Codes-Panel offen → Countdown-Ring ab 12 Uhr, **im Uhrzeigersinn**, Lücke = Restzeit (30 s). Dahinter die graue Kapsel eines normalen offenen Menüleisten-Elements (volle Status-Item-Breite, vollständig runde Enden, Icon bleibt in normaler Größe). Die Slot-Breite bleibt `squareLength`, damit Nachbar-Icons nicht springen.

### Settings

- Toolbar-Tabs: **General** (Login, App Lock, Sprache, iCloud Sync), **Data** (CSV Import/Export + alle Daten löschen), **Upgrade** (Pro kaufen/wiederherstellen — Tab entfällt mit Pro). Icon Data: `internaldrive`.
- Sprache in General: Standard **Automatic** (macOS-Sprache). Optional Override (`appLanguage` in UserDefaults → `AppleLanguages`); Wechsel fragt nach Neustart (`AppLanguage.relaunch`).
- Data / Import·Export: allgemeines CSV mit Spalten `Title,URL,Username,Password,Notes,OTPAuth` (u. a. Apple Passwords). Import erkennt auch deutsche Header (`Titel`/`Benutzername`/`Passwort`/`Notizen`), Semikolon-CSV (Numbers/Excel DE), UTF-16 und Apple-`otpauth://totp?secret=…`. Duplikate mergen (Secret bzw. Name+URL+Benutzername); Zeilen ohne Token = Passwort-Konten. Import: `NSOpenPanel` (CSV-Datei). Export: Ordnerwahl (`NSOpenPanel`, nur Ordner) — ein Klick markiert den Ordner, **Export** speichert die CSV dort; Doppelklick öffnet den Ordner nur zum Hineingehen. Dateiname ist `2FA-Datum.csv`. Dialoge nach kurzem `.regular`. Debug-Entitlements: `user-selected.read-write` + `files.downloads.read-write`. Smoke: `2FA -transferSmokeTest` (apple + german).
- **Delete All Data** im Data-Tab: Warn-Dialog, danach immer `LocalAuthentication` (`deviceOwnerAuthentication`) — auch wenn App Lock aus ist oder die Grace-Frist noch läuft. Löscht alle Konten lokal unwiderruflich; bei angeschaltetem iCloud-Sync wird auch der leere Stand in den Ubiquitous-KV geschrieben.
- Eine bestehende Anmeldung gilt auch für die Einstellungen. Bei **Sofort** fragt das nächste Öffnen der Codes wieder nach, nicht ein zweites Mal für die Einstellungen im selben Besuch.
- Keine Kontenliste. Anlegen, Bearbeiten und einzelnes Löschen gibt es nur im Codes-Panel.

### Persistenz

- Konten: App Group `AUP84ZCD2B.ga.sgroi.menu-2fa` + `UserDefaults` → `authItems` (JSON `[LaunchItem]`).
- App Lock: `requireAuthentication` (ebenfalls App Group, damit das Widget es sieht). `authenticationGraceInterval` ist die Frist in Sekunden (`0` = sofort). `authenticationGrantedAt` ist der Zeitpunkt der letzten erfolgreichen Anmeldung.
- **2FA Pro** (`ga.sgroi.menu2fa.pro`, 2,99 €): Kauf im Einstellungsfenster (`purchase(confirmIn:)`). Debug-Builds kaufen über `Configuration.storekit` (lokaler Xcode-Testkauf, keine Apple-Account-Anmeldung). Optionaler Sync (`syncsWithiCloud`) schreibt `NSUbiquitousKeyValueStore` inkl. Tokens, Passwörtern und Notizen nur bei Pro, angeschaltetem Sync und vorhandenem iCloud-Konto. Ohne Pro kein Sync. Widget-Kopieren nur mit Pro (`proUnlocked` in der App Group).
- Widget: mehrere Instanzen; Konto nur im Widget-Edit-Modus wählen. Die ganze Kachel ist der Knopf. Mit Pro kopiert die Menüleisten-App den Code **einmal** (die Extension schreibt die Zwischenablage nicht) und zeigt **Copied**. Ohne Pro zeigt die Kachel **Pro** und kopiert nicht. Settings bleiben zu. Nichts davon in Settings.

### Icon-Priorität

Custom image → Emoji → URL-Favicon → Lock-Placeholder.

## Datei → Verantwortung (Kurz)

| Datei | Verantwortung |
| --- | --- |
| `Menu_2FAApp.swift` | Entry, Accessory, Status Item installieren |
| `StatusItemController.swift` | Menüleiste / Menüs / Ring / Copy-Feedback / Lock-Gate |
| `CodesPanel.swift` | Codes-Panel: Suche, Liste, Plus, Kontextmenü-Icon |
| `Shared/TOTP.swift` | Crypto + Restzeit (App + Widget) |
| `Shared/AppGroup.swift` / `SharedAccountStore.swift` | App-Group-Defaults, Widget-Konto-Snapshot |
| `Menu 2FA Widget/` | WidgetKit-UI: ein Widget = ein Konto, Klick kopiert Code |
| `Menu 2FA Intents/` | Intents-Extension: Account-Liste für **Edit 2FA…** |
| `Shared/SelectAccount.intentdefinition` | Widget-Edit „Edit 2FA…“ + Dreh-Sheet (Account wie Location beim Wetter) |
| `Shared/CopyTOTPIntent.swift` | Klick kopiert den Code |
| `LaunchItem.swift` | Modell + Icon zeichnen |
| `LaunchItemStore.swift` | CRUD + Pasteboard + CSV-Import-Merge |
| `AccountCSVTransfer.swift` | CSV lesen/schreiben (Title/URL/Username/Password/Notes/OTPAuth) |
| `SettingsView.swift` | Toolbar-Tabs General / Data / Upgrade |
| `GeneralSettings.swift` | Launch at Login, Sprache, App Lock, iCloud Sync |
| `AppLanguage.swift` | Sprach-Override (Automatic / Locale-Code) + Relaunch |
| `TransferSettings.swift` | Data: Import, Export, Delete All Data + Dateidialoge |
| `ProStore.swift` | IAP 2FA Pro (StoreKit 2) |
| `iCloudListSync.swift` / `AuthItemCloudSchema.swift` | iCloud KV Sync |
| `EditorWindowController.swift` | Settings-Fenster + Toolbar |
| `ItemEditorView.swift` | Konto anlegen und bearbeiten im Codes-Panel |
| `QRCodeImport.swift` | QR-Erkennung / Kamera / Bilddatei / Bildschirmausschnitt |
| `AppLock.swift` | LAContext-Gate |
| `LaunchAtLogin.swift` | Login Item |
| `IconURLFetcher.swift` | Netzwerk nur für Favicons |
| `Localizable.xcstrings` | Strings |
| `launch.sh` | Debug-App neu öffnen |

Xcode: Ordner `Menu 2FA/` ist **PBXFileSystemSynchronizedRootGroup** — neue Swift-Dateien dort werden auto-inkludiert. `Shared/` wird in App, Widget und Intents-Extension kompiliert; Widget-Dateien nur in `Menu 2FA Widget/`. `Menu 2FA Intents/` liefert die Account-Liste für **Edit 2FA…**.

## IDs

- Bundle: `ga.sgroi.menu-2fa`
- Team: `AUP84ZCD2B`
- Deployment: macOS 15.0+
- ASC App: `6806774047`
- GitHub (privat): `https://github.com/0nhub/menu-2fa`
- Releases nur als `1.1`, `1.2`, `1.3` usw.; nie Patch-Versionen wie `1.1.1`.
- `CURRENT_PROJECT_VERSION` bei jedem Upload erhöhen.

## Website (separates Repo `sgroi.ga`)

Bei geänderten Produktaussagen mitpflegen:

- `src/pages/menu-2fa.html` + DE-Variante
- Privacy `#authenticator`, Terms (Secrets/Codes)
- `src/data/support-overrides.json`, `src/data/projects.json`
- Build: `python3 src/scripts/build.py`

## App-Store-Kontext (Stand)

Frühere Ablehnung: Guideline **2.1 Information Needed** (Screen Recording + Review-Notes), kein Crash-Bug. Review-Video hängt der Mensch an die ASC-Antwort.

## Smoke nach Änderungen

- [ ] Lock-Icon in der Menüleiste
- [ ] Account mit Base32 und mit `otpauth://` anlegen
- [ ] QR-Import über Kamera, Bilddatei und Bildschirmbereich
- [ ] Linksklick öffnet Codes-Panel; Copy-Icon kopiert Code + Checkmark; Klick auf die Zeile öffnet das Konto (Edit/Delete); Rechtsklick auf die Zeile: Bearbeiten, Benutzername/Code/Passwort kopieren, Löschen nach Dialog
- [ ] Suche filtert Konten; Plus öffnet das Hinzufügen im Codes-Panel, ohne das Einstellungsfenster; Menü-Icon zeigt Settings / Lock / Login / Support / More Apps / Quit
- [ ] Countdown-Ring bei offenem Codes-Panel
- [ ] Rechtsklick: Settings / Lock / Login / Support / More Apps / Quit (mit Trennlinien)
- [ ] Settings-Tabs General / Data / Upgrade, ohne Kontenliste; iCloud nur mit Pro
- [ ] CSV exportieren und wieder importieren; Passwort-Zeilen ohne OTP landen als Konten
- [ ] Delete All Data: Warn-Dialog + Auth, danach leere Liste (auch nach Neustart)
- [ ] App Lock blockiert Codes bis Auth OK; danach gilt die Frist aus General (sofort oder Minuten/Stunden/Tage/Wochen), auch nach einem Neustart
- [ ] Edit/Delete überlebt Neustart; Löschen fragt immer zuerst im Dialog nach; Konten stehen alphabetisch nach Namen
- [ ] Icon-Priorität stimmt
- [ ] Mehrere Widgets anlegen, im Edit-Modus je ein Konto wählen, Logo+Name sichtbar, Klick kopiert Code
