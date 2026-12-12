# FileDuo 2.0 RC3 – File Management & Transfer

[Deutsch](#deutsch) · [English](#english)

**Two panels. One workflow.** · Native dual-pane file manager for macOS.

**[DMG herunterladen / Download DMG](https://github.com/hboxleitner/FileDuo/releases/download/v2.0.0-rc3/FileDuo-2.0-RC3-Universal-Testbuild.dmg)** · [SHA-256](https://github.com/hboxleitner/FileDuo/releases/download/v2.0.0-rc3/FileDuo-2.0-RC3-Universal-Testbuild.dmg.sha256) · [Release](https://github.com/hboxleitner/FileDuo/releases/tag/v2.0.0-rc3)

![FileDuo RC3 – native screenshot, anonymized example data](docs/FileDuo-anonymisiert.png)

*Originalansicht mit anonymisierten Beispieldaten / Native screenshot with anonymized example data.*

**Pre-release / Vorabversion:** ad-hoc signed, not Apple-notarized. Use disposable test data first.

Release candidate based on FolderCopy Light 1.8.0 B1 · macOS 13+ · Intel / Apple Silicon.

## Projektstruktur / Repository layout

- [Quellcode / Source](Quellcode/) · [Tests](Tests/)
- [Versionshistorie / Changelog](CHANGELOG.md) · [Release notes](RELEASE.md)
- [Archiv früherer Entwicklungsnotizen / Historical development notes](docs/archive/)

## Deutsch

### Installation
Für die fertige DMG ist kein Xcode erforderlich. DMG öffnen und FileDuo in Programme ziehen. Die Testversion ist nicht Apple-notarisiert; macOS kann sie blockieren. Nur aus vertrauenswürdiger Quelle verwenden und SHA-256 prüfen.

### Build aus Quellcode
Vollständiges Xcode installieren und einmal öffnen. Archiv entpacken und `DMG-erstellen.command` ausführen. Die verifizierte Universal-DMG und ihre SHA-256-Datei stehen in `Distribution`. Nur wenn DMG-Erstellung/Prüfung fehlschlägt, bleibt die signierte App zusätzlich als ZIP mit Prüfsumme erhalten. Ohne Developer-ID und Notarisierung ist es eine Testversion. Die bestehende Bundle-ID und Einstellungs-/Wiederaufnahmeverzeichnisse wurden beibehalten; B16 als Rückfallversion sichern.

### File Explorer
Start standardmäßig im Explorer. Links blau, rechts grün. Standard-Sortierung bei Programmstart: Hinzugefügt am, neueste Einträge oben, unbekannte Daten zuletzt. Fenstertrennung und Spaltenbreiten bleiben veränderbar. Home öffnet Downloads, HDD das Hauptlaufwerk, Laufwerke die eingebundenen Freigaben. Pfad-Copy kopiert den geöffneten Ordner. Neuer Tab und Plus öffnen oder merken einen Ordner; Tabs haben eigenen Navigationsverlauf und können innerhalb einer Seite verschoben werden. Die gespeicherten Tabs bleiben erhalten; aktiver Pfad wird nur mit „Letzte Pfade merken“ wiederhergestellt. Favoriten > Favoriten verwalten: Namen, Gruppen und Reihenfolge ändern, ohne Dateien zu verändern. Augen-Symbol: Vorschau einer ausgewählten Datei. Weitere Optionen: Bildminiaturen, versteckte Dateien, Mitteilungen, Updateprüfung.

Tastatur: ⌘C/⌘V kopieren/einfügen; ⌘⌥V verschiebt nur auf demselben Laufwerk; ⌘D dupliziert; ⌘Z macht unterstützte Umbenennungen/Verschiebungen rückgängig; ⌘⌫ verschiebt in den Papierkorb; ⌘↑ öffnet den übergeordneten Ordner; ⌘R aktualisiert; Return benennt um; Leertaste öffnet/schließt Quick Look; Pfeiltasten blättern; Escape schließt Vorschau. Externes Ziehen einzelner Dateien bleibt unterstützt; interne Mehrfachkopien per Drag & Drop bleiben erhalten. Keine endgültige Löschung als automatischer Papierkorb-Ersatz.

### Kopieren und Aufräumen
Copy-Button startet den Kopiervorgang. Währenddessen steht Anhalten fest rechts. Nach dem Anhalten Fortsetzen oder Aufräumen wählen. Aufräumen bietet Auftrag behalten oder verwerfen; nur eindeutig nachgewiesene unveränderte Auftragskopien und neue leere Ordner werden entfernt. Nach unterbrochenem Aufräumen muss dieses vor dem Fortsetzen erneut ausgeführt werden. Nicht eindeutig zuordenbare Dateien bleiben erhalten. Vorhandene Dateien werden nicht überschrieben; im Wiederaufnahmemodus werden vorhandene Ziele geprüft und abweichende Dateien als Konflikt behandelt. Neu kopierte Dateien werden mittels SHA-256 geprüft; NAS-Server-Persistenz ist dadurch nicht garantiert.

Im Modus File Transfer können Quellen, Ziel und Filter gewählt und als Profile gespeichert werden. Kopiervorschau liest lediglich Verzeichnisse und schreibt ein lokales Vorschauprotokoll. Warteliste speichert bis zu 50 vorbereitete Aufträge; Laden und Starten erfolgt bewusst manuell, Entfernen löscht nur den Eintrag. Keine automatische Mehrfach-Zielverarbeitung. Kopierhistorie enthält nun auch Explorer-Aufträge. Die Geschwindigkeitsanzeige beschreibt die Schreibphase; Restzeit ist eine Schätzung, nicht die tatsächliche Netzwerkbandbreite oder Garantie.

### NAS
Freigaben über Laufwerke oder NAS verbinden auswählen; macOS übernimmt SMB-Anmeldung und Schlüsselbund. Tatsächlicher Einhängepfad ist maßgeblich (z. B. `/Volumes/share-1`). Die Lesbarkeitsanzeige ist ein Metadaten-/Zugriffstest, kein vollständiger Datentransfertest. Bei Unterbrechung wird der ursprüngliche Einhängepunkt benötigt. „NAS verbinden …“ im unterbrochenen Auftrag öffnet eine aus der SMB-Identität abgeleitete, von Zugangsdaten bereinigte Adresse oder den manuellen Dialog. Kein automatischer Wechsel auf einen anderen Einhängepunkt.

### Tests
`Tests/Tests-ausführen.command` startet portable Tests und auf macOS zusätzlich echte Kopierkern-/POSIX-Tests in temporären Testverzeichnissen. `Tests/TESTPLAN.md` enthält manuelle NAS-, GUI- und Aufräumtests. RC2 wurde hier nur auf Linux syntaktisch und hinsichtlich portabler Modelle geprüft. Keine produktiven Daten für erste Tests verwenden. Details/Umfang: `docs/archive/NEU-1.8.0-B1.txt`.

## English

### Installation
No Xcode is required for the downloadable DMG. Open it and drag FileDuo to Applications. This build is not Apple-notarized; macOS may block it. Verify the SHA-256 checksum and use trusted sources only.

### Build from source
Install and open full Xcode, extract this package and run `DMG-erstellen.command`. The verified universal DMG and SHA-256 checksum appear in `Distribution`. A signed rescue app ZIP remains only if the final DMG process fails. This is a test build, not a notarized production release. The bundle identifier and existing settings/recovery locations are retained; keep B16 as a fallback.

### Explorer
The app starts in Explorer. Blue left pane, green right pane. Startup ordering is Date Added descending, newest files and folders first, unknown dates last. Home opens Downloads; HDD opens the main volume; Drives lists mounted volumes. Copy beside the path copies the current directory path. Tabs have stable identities, separate navigation histories and persistent storage; reorder them within one pane. The last active directory is restored only if Remember Last Paths is enabled. Favorites can be named, grouped, reordered or removed without changing actual files. The eye button toggles an inline Quick Look preview for one selected file. Optional image thumbnails and copy notifications are in the options menu.

Keyboard: Cmd+C/V copies/pastes, Cmd+Option+V moves within the same volume only, Cmd+D duplicates, Cmd+Z undoes supported moves/renames, Cmd+Backspace moves selected items to Trash, Cmd+Up opens the parent and selects the former child, Cmd+R refreshes, Return renames, Space toggles Quick Look, arrows navigate the preview, Escape closes it. External single-file dragging and internal multi-selection copying remain supported. There is no automatic permanent-delete fallback.

### Copying, recovery and cleanup
The copy button starts the operation. Stop is fixed at the right edge; after the worker stops, Resume and Cleanup are available. Cleanup can retain or discard the saved job. Only provably owned, unchanged output files and newly created empty directories may be removed. An interrupted cleanup is persisted and must be completed before resuming the job. Existing and ambiguous files are retained. The SHA-256 content check and exclusive destination creation remain active; this is not a guarantee of physical persistence on a NAS.

File Transfer offers a read-only forecast, saved profiles, and a persistent manual waiting list (up to 50). Loading and starting are explicit actions; removing a waiting item does not affect the filesystem. The shared history records classic and Explorer copy attempts. Processed data includes skipped and staged bytes; newly copied data is counted separately after successful publication. Write-phase rate and file-count-based ETA are estimates.

### Network drives
Use the mounted share's actual path, not just its server name. SMB login is handled by macOS, with optional Keychain credentials. A stopped NAS job offers an explicit reconnect action; the original mount identity/path is required. No credentials are embedded in reconnect URLs. A per-worker publication-method hint avoids repeatedly testing unsupported SMB calls. All methods remain exclusive; failures other than explicitly unsupported operations do not enable a weaker fallback.

### Testing and release
Run `Tests/Tests-ausführen.command`; macOS also runs native engine and POSIX tests using disposable temporary directories. See `Tests/TESTPLAN.md` for real NAS disconnects, cleanup, timestamps and UI checks. Linux validation covers syntax and 27 portable Swift tests, not the native app or real SMB. `docs/archive/NEU-1.8.0-B1.txt` lists implemented features and known limitations. `RELEASE.md` documents the publication steps. The optional update checker requires a public GitHub owner/repository and an explicit Check action; it has no default endpoint and does not install updates.

## Namenswechsel / Rename
FileDuo 2.0 RC3 basiert auf FolderPilot 2.0 RC2 (Sprachumschaltung) und FolderCopy Light 1.8.0 B1. Bundle-ID, interne Einstellungsnamen, Application-Support-Pfade und temporäre Kopiernamen bleiben absichtlich gleich. Nicht beide Apps gleichzeitig verwenden, da sie dieselben Auftragsdaten nutzen. Vor dem Wechsel aktive Aufträge beenden und die vorherige App sichern. Die 1.8.0-Funktionsgrenzen gelten weiterhin.

FileDuo 2.0 RC3 is the renamed FolderPilot 2.0 RC2, based on FolderCopy Light 1.8.0 B1. The bundle identifier, preferences, recovery directory and temporary file naming remain unchanged intentionally. Do not run both versions concurrently. Stop active jobs before upgrading and keep the previous app as a fallback.

## Sprache / Language (RC2)

**DE / EN** in der Kopfzeile neben der Darstellung wechselt die Anzeigesprache ohne Neustart. Die Auswahl wird gespeichert; Deutsch bleibt die Vorgabe. Beide Betriebsarten, Werkzeugleisten, Menüs, Spaltenbeschriftungen, app-eigene Dialoge, Tooltips und viele laufende Status-/Fehlermeldungen nutzen dieselbe Sprachwahl. Dateinamen, Pfade, interne Auftragswerte und Sicherheitsnachweise bleiben unverändert. Technische Rohprotokolle, einzelne Detaildiagnosen sowie systemeigene Finder-, SMB- und Quick-Look-Dialoge können weiterhin der ursprünglichen bzw. macOS-Sprache folgen. Datums- und Größenformatierung folgt weiterhin den Systemeinstellungen.

Use **DE / EN** beside Appearance to switch the interface language without restarting. The selection is saved; German is the default. Both modes, toolbars, menus, column labels, app-owned dialogs, tooltips and many live status/error messages use the same setting. Paths, filenames, stored job values and safety records are unchanged. Raw diagnostic logs, individual detailed error messages and macOS-owned Finder, SMB and Quick Look UI may remain in their original or system language. Dates and size formatting still follow system settings.

RC2: `docs/archive/NEU-2.0-RC2.txt` documents the update. The existing copy engine and application icon are byte-for-byte unchanged. 27 portable Swift tests passed; RC3 was subsequently built successfully as a universal macOS binary and the DMG was verified; comprehensive GUI and NAS regression tests remain outstanding.

## Lizenz / License
Keine Open-Source-Lizenz festgelegt. Die Veröffentlichung des Quellcodes erteilt keine pauschale Nutzungslizenz. / No open-source license has been selected; public source availability does not grant a general license.
