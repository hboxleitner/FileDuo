# FileDuo 3.0 B11 – Open Directory Drop Fix

Internal test build 30013; macOS 13+, Intel and Apple Silicon. Standalone CardCopy 7.0 RC1 build 74. B8.2 native build succeeded on the user's Mac. GitHub unchanged.

## B11 current behavior
The blank space below the list or grid is a dedicated native AppKit drop destination, including empty directories. Dropping there moves into the currently loaded directory on the same volume; Option copies. Existing folder-row drops and the header copy action remain available. The destination must be the loaded directory or a direct child; same-directory and descendant drops are rejected. The existing background identity validation, move worker, exclusive publication and undo behavior remain unchanged. No filesystem calls are added to drag hover. A bounded footer remains available at the end of long lists. 181 portable tests passed; native compilation and GUI/SMB behavior remain to be verified on macOS.

## B10 behavior (history) – Explorer Interaction Fix

FileDuo build 30012. The two Explorer panes use equal fixed widths, not a resizable HSplitView. List rows have stable heights; selecting rows or showing the Trash control no longer changes their layout. The list uses explicit selection and a native AppKit mouse/drag/drop surface for both list and grid rows. Shift-click selects through the clicked row without calling scrollTo; Command-click toggles an entry. Keyboard arrows and type-ahead explicitly scroll only to the new lead. A selected group is preserved while starting a drag; a plain click without dragging collapses the group on mouse-up. The native context menu retains the existing commands. Native row focus, hit-testing, scrolling, context menus and drag/drop must be verified on a Mac.

Selection lookup uses a per-directory index rather than scanning the entire directory for each selection. Folder measurements are debounced and old measurements are cancelled; measured snapshots for other rows are retained until directory changes or explicit refresh, with a bounded nonselected snapshot cache. NAS directory polling and icon optimizations from B9 remain. Actual GUI/NAS latency is not measured here. Folder sizes are snapshots; sorting by size may reorder rows when a background calculation completes.

Folder drops now use AppKit's registered pasteboard type and NSDraggingSession, with an ephemeral same-process token and a single claimed session. Filesystem preparation, identity checks, exclusive rename and verified same-volume regular-file fallback are retained. Option-drop copies; automatic cross-volume moves are still refused, with a status message. Header/empty-pane drops remain copies. No source deletion based merely on AppKit's returned drag operation. Complete folder moves still require exclusive rename support. External drags retain the single-file URL behavior. The B9 deletion policy is unchanged: NAS Command-Backspace can permanently delete entire selected trees without confirmation. Test with disposable data only.

CardCopyKit, standalone CardCopy (7.0 RC1 build 74), both copy cores, ExplorerMoveWorker, ExplorerNASRemoval and the two-DMG workflow are unchanged. See `Tests/B10-TESTPLAN.md` and `Tests/B10-RESULTS.txt`. 170 portable checks passed; native compilation and GUI/SMB acceptance remain pending. The historical sections below do not override the current B10 behavior.

## B9 behavior (history)

- Hidden CardCopy content is suspended while its state/worker survives. Explorer refreshes stop in inactive workspaces and inactive apps; remote polling intervals are increased, obsolete queued reads cancelled, selection computations cached, and NAS icons use cached type icons rather than per-path lookups on the UI thread. Lock status polling is reduced; actual mutation locks are unchanged. Some existing copy preflight and already-running filesystem operations can still block. Runtime improvement has not yet been measured on macOS.
- Command-Backspace: native Trash first, then an existing safe NAS recycle folder if applicable. When those are explicitly unsupported, selected NAS files **and directories** may be removed directly without confirmation, as requested. This may be permanent and a failed recursive operation may leave a partially removed tree. Permission, conflict and I/O errors do not authorize fallback. Descriptor-relative traversal rejects symlink following, changed identities and mounted descendants. The context-menu/button confirmation remains. Never test with valuable data.
- Folder-row drops use background preparation, separate targets and a single-use drag token. Default same-volume move uses exclusive rename; when explicitly unsupported, regular files may use exclusive creation, metadata copy, synchronization and SHA-256 verification before source removal. Failure may leave a partial destination and recovery marker; inspect manually. Folder moves still require exclusive rename; cross-volume moves are not automatic. Option-drop copies via the existing verified copy engine. Pane-header and empty-pane drops copy. Undo is conditional on identity verification and success.
- Both copy engines are unchanged. CardCopy's shared UI scheduling changes apply to both apps. Two DMGs, one command. 154 portable checks passed; native compilation, native move checks, SMB/GUI behavior and real performance measurements remain pending. See `Tests/B9-TESTPLAN.md`.
- Optional timings: quit FileDuo, then run `FILEDUO_PERF=1 /Applications/FileDuo.app/Contents/MacOS/FileDuo` in Terminal (adjust path if necessary). Refresh timings include entry count, duration and remote status, not file paths. Compare the same folder and view with B8.2; ordinary error logs may contain private paths.

The older sections below describe historical versions, not the current deletion or drag/drop behavior.

## Build / Erstellung

Run `./DMG-erstellen.command` from the extracted package on a Mac with full Xcode. The command runs both test suites, builds both apps once, checks the two DMGs and SHA-256 files, and opens a fresh `Distribution/Build-…/` directory. Successful builds contain exactly two DMGs, no combined suite. Internal `.build-*.sh` scripts are not alternative user-facing build commands. Earlier builds are not overwritten. Test builds use ad-hoc signing unless a valid Developer ID and notarization configuration are supplied.

## B8.2 CardCopy Build Fix (history)

The supplied B8.1 native FileDuo tests pass on macOS, but the first CardCopy cancellation assertion fails without a worker diagnostic. A probable cause is Foundation directory enumeration returning a different absolute path spelling than the canonical root, as seen in the preceding FileDuo issue. CardCopy now constructs child URLs relative to the already canonical source/target parent (including numbered variants). Symlink rejection and all exclusive publication, hashing, conflict, and resume rules remain in force. The self-test checks exact enumeration paths, asserts the actual cancellation flag and status, and prints counters and the recent test log on failure instead of trapping. Native CardCopy tests remain mandatory. The precise cause and fix require confirmation on macOS. No FileDuo engine, Explorer behavior, icons, or GitHub changes.

## B8.1 Build Fix (history)

The native B8 test log showed an enumerated `/private/var/...` source and an incorrectly truncated relative destination. Directory traversal now validates the full root prefix and, only if needed, compares physical root and parent paths using `realpath` without resolving the leaf symlink. Non-matching entries abort rather than generating invalid destination paths. The original source path spelling is retained for job checks. Exclusive creation failures include errno. The shared copy engine therefore has a targeted traversal fix affecting both File Transfer and Explorer, but its publication, hashing, retry, and overwrite policies are unchanged. CardCopyKit and the B8 NAS Trash/drag and drop implementation remain unchanged. Eight additional portable path checks and two native regression checks cover exact names and nested copying. Compiler-warning fixes use explicit weak capture assignments and a Swift String cache key. Native tests remain mandatory; failed tests prevent packaging, with a clear error instead of a top-level Swift trap. macOS verification is pending.

## B8 Explorer changes (history)

- Command-Backspace retains the B7 visible-selection/focus safeguards. Native macOS Trash is always attempted first. On an explicitly unsupported SMB operation only, try an existing, unambiguous `@Recycle` or `#recycle` directory at the mounted share root with exclusive rename. No recycle directory is created, no existing target is overwritten. A name conflict, ambiguous folder, mount change or other I/O error stops that operation. NAS configuration and recovery are not inferred from a directory name alone.
- If the native and exclusive recycle operations are explicitly unsupported, an unchanged regular SMB file may be removed by the server **only after a separate critical confirmation** (Cancel is the default). The server may permanently delete it. No directory recursion or symlink following. Cancel or unsupported conditions leave the affected source untouched. Never assume Finder or server deletion is recoverable. The actual NAS configuration and error code still need native testing.
- Trash diagnostics (native operation, NSError domain/code, underlying error, paths and outcome) are written to `~/Library/Application Support/FolderCopyLight/trash-*.log`; open with Explorer's Protokoll button. Logs contain private paths: anonymize before sharing. Pending copy jobs block trash/move until resumed or cleaned up.
- Internal file/folder drag onto a folder row in list or grid view: default move within the same mounted volume, exclusive rename only, no overwrite. A selected group is restricted to visible entries; source/target identities and mount are checked. Ctrl/Command selection behavior unchanged. Option (⌥) at drop time copies instead via the existing verified copy engine. Dropping on the other pane background retains the earlier copy behavior. Folder targets are highlighted. Undo (Cmd+Z) works for successfully moved entries with verified identity. A failed batch may have moved earlier items; status indicates partial result.
- Cross-volume move and move on an SMB server without exclusive rename are intentionally not emulated with copy/delete; use Option-copy and independently verify before removing sources. No automatic source deletion after copy. Native SwiftUI drag/drop dispatch, focus, real SMB recycle behavior and DMG builds remain unverified here.
- In B8, the existing FileDuo CopyEngine, File Transfer sources, all CardCopyKit sources and both original icons were byte-for-byte unchanged from B7. B8.1 modifies the shared traversal as described above; File Transfer UI and all CardCopyKit sources remain unchanged. No changes to GitHub. See `Tests/B8-TESTPLAN.md`.

## B4 – Auftragskoordination / Job coordination

Die bisherige Hauptnavigation bleibt unverändert. Kein zusätzlicher Umschalter, keine Fortschrittsanzeige an den Haupttabs. Die Steuerung verbleibt in den jeweiligen Ansichten. Beim Wechsel in einen anderen Tab bleibt der laufende Auftrag aktiv und wird unten kompakt angezeigt; die Details sind optional aufklappbar. Kein automatischer Start vorgemerkter Aufträge, keine parallelen Kopieraufträge.

Die neue lokale, pro Benutzer gemeinsame `flock`-Sperre verhindert konkurrierende unterstützte B4-Dateioperationen in FileDuo und der eigenständigen CardCopy-App. Sie wird vor Kopierstart, Wiederaufnahme, Aufräumen, Vorschau und den abgesicherten Explorer-Dateioperationen erworben und bis zum tatsächlichen Abschluss gehalten. Pause oder Stop-Anforderung geben die Sperre nicht vorzeitig frei. Ordnerdialoge sind ohne Sperre nur lesend; CardCopy-CSV-Export ist ebenfalls geschützt. Die Original-Worker bleiben unverändert. Externe Sperren werden in den Apps regelmäßig geprüft; die tatsächliche Freigabe erfolgt unmittelbar vor dem Start über den Betriebssystem-Lock. Ein Fehler beim Erwerben blockiert die Operation. Nur die beiden aktualisierten Apps desselben Benutzers auf demselben Mac werden koordiniert; Finder, ältere Builds, andere Benutzer und andere NAS-Clients bleiben außerhalb dieser Sperre. Stoppen und vollständig beenden, bevor die Apps geschlossen oder ersetzt werden. Keine automatische Auftragsübernahme nach Absturz; die vorhandene Wiederaufnahme bleibt maßgeblich.

The existing main tabs remain unchanged, and the original workspace controls remain the only job controls. A compact, expandable read-only status appears below a different workspace while a local job runs. A per-user local OS advisory lock prevents overlapping supported operations in the updated apps. It is held until worker completion and checkpoint/report finalization; paused jobs retain it. External programs, earlier builds, other accounts and other NAS clients are not protected. Do not quit or close while work is running. Stop and wait first. No automatic queue dispatch.

CardCopy uses the original algorithms, GUI, settings and reports with separate host-specific storage as in B3. The standalone app and integrated workspace use the same module. Both original icons and both copy workers remain unchanged. No migration of standalone settings. See [architecture](docs/ARCHITECTURE.md), [CardCopyKit](CardCopyKit/README.md) and [B4 native test plan](Tests/B4-INTEGRATION-TESTPLAN.md). 73 portable Linux checks passed including real separate-process locking; native macOS build, GUI, DMG and NAS tests remain pending. Only use disposable data for initial tests. No GitHub publication.

## Historical RC3 documentation

# FileDuo 2.0 RC3 – File Management & Transfer

[Deutsch](#deutsch) · [English](#english)

**Two panels. One workflow.** · Public download and native screenshot pending / Öffentlicher Download und neuer Screenshot folgen nach dem Test.

**Pre-release / Vorabversion:** ad-hoc signed, not Apple-notarized. Use disposable test data first.




Release candidate based on FolderCopy Light 1.8.0 B1 · macOS 13+ · Intel / Apple Silicon.

## Deutsch

### Installation und Build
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

### Build and installation
Install and open full Xcode, extract this package and run `DMG-erstellen.command`. The verified universal DMG and SHA-256 checksum appear in `Distribution`. A signed rescue app ZIP remains only if the final DMG process fails. This is a test build, not a notarized production release. The bundle identifier and existing settings/recovery locations are retained; keep B16 as a fallback.

### Explorer
The app starts in Explorer. Blue left pane, green right pane. Startup ordering is Date Added descending, newest files and folders first, unknown dates last. Home opens Downloads; HDD opens the main volume; Drives lists mounted volumes. Copy beside the path copies the current directory path. Tabs have stable identities, separate navigation histories and persistent storage; reorder them within one pane. The last active directory is restored only if Remember Last Paths is enabled. Favorites can be named, grouped, reordered or removed without changing actual files. The eye button toggles an inline Quick Look preview for one selected file. Optional image thumbnails and copy notifications are in the options menu.

Keyboard: Cmd+C/V copies/pastes, Cmd+Option+V moves within the same volume only, Cmd+D duplicates, Cmd+Z undoes supported moves/renames, Cmd+Backspace moves selected items to Trash, Cmd+Up opens the parent and selects the former child, Cmd+R refreshes, Return renames, Space toggles Quick Look, arrows navigate the preview, Escape closes it. External single-file dragging and internal multi-selection copying remain supported. B8 adds internal folder-target moves and Option-copy; only same-volume exclusive rename is used for moves. There is no automatic permanent-delete fallback. Explicitly confirmed SMB removal is limited to regular files.

### Copying, recovery and cleanup
The copy button starts the operation. Stop is fixed at the right edge; after the worker stops, Resume and Cleanup are available. Cleanup can retain or discard the saved job. Only provably owned, unchanged output files and newly created empty directories may be removed. An interrupted cleanup is persisted and must be completed before resuming the job. Existing and ambiguous files are retained. The SHA-256 content check and exclusive destination creation remain active; this is not a guarantee of physical persistence on a NAS.

File Transfer offers a read-only forecast, saved profiles, and a persistent manual waiting list (up to 50). Loading and starting are explicit actions; removing a waiting item does not affect the filesystem. The shared history records classic and Explorer copy attempts. Processed data includes skipped and staged bytes; newly copied data is counted separately after successful publication. Write-phase rate and file-count-based ETA are estimates.

### Network drives
Use the mounted share's actual path, not just its server name. SMB login is handled by macOS, with optional Keychain credentials. A stopped NAS job offers an explicit reconnect action; the original mount identity/path is required. No credentials are embedded in reconnect URLs. A per-worker publication-method hint avoids repeatedly testing unsupported SMB calls. All methods remain exclusive; failures other than explicitly unsupported operations do not enable a weaker fallback.

### Testing and release
Run `Tests/Tests-ausführen.command`; macOS also runs native engine and POSIX tests using disposable temporary directories. See `Tests/TESTPLAN.md` for real NAS disconnects, cleanup, timestamps and UI checks. Linux validation covers syntax and 127 portable Swift tests, not the native app or real SMB. `docs/archive/NEU-1.8.0-B1.txt` lists implemented features and known limitations. `RELEASE.md` documents the publication steps. The optional update checker requires a public GitHub owner/repository and an explicit Check action; it has no default endpoint and does not install updates.

## Namenswechsel / Rename
FileDuo 2.0 RC3 basiert auf FolderPilot 2.0 RC2 (Sprachumschaltung) und FolderCopy Light 1.8.0 B1. Bundle-ID, interne Einstellungsnamen, Application-Support-Pfade und temporäre Kopiernamen bleiben absichtlich gleich. Nicht beide Apps gleichzeitig verwenden, da sie dieselben Auftragsdaten nutzen. Vor dem Wechsel aktive Aufträge beenden und die vorherige App sichern. Die 1.8.0-Funktionsgrenzen gelten weiterhin.

FileDuo 2.0 RC3 is the renamed FolderPilot 2.0 RC2, based on FolderCopy Light 1.8.0 B1. The bundle identifier, preferences, recovery directory and temporary file naming remain unchanged intentionally. Do not run both versions concurrently. Stop active jobs before upgrading and keep the previous app as a fallback.

## Sprache / Language (RC2)

**DE / EN** in der Kopfzeile neben der Darstellung wechselt die Anzeigesprache ohne Neustart. Die Auswahl wird gespeichert; Deutsch bleibt die Vorgabe. Beide Betriebsarten, Werkzeugleisten, Menüs, Spaltenbeschriftungen, app-eigene Dialoge, Tooltips und viele laufende Status-/Fehlermeldungen nutzen dieselbe Sprachwahl. Dateinamen, Pfade, interne Auftragswerte und Sicherheitsnachweise bleiben unverändert. Technische Rohprotokolle, einzelne Detaildiagnosen sowie systemeigene Finder-, SMB- und Quick-Look-Dialoge können weiterhin der ursprünglichen bzw. macOS-Sprache folgen. Datums- und Größenformatierung folgt weiterhin den Systemeinstellungen.

Use **DE / EN** beside Appearance to switch the interface language without restarting. The selection is saved; German is the default. Both modes, toolbars, menus, column labels, app-owned dialogs, tooltips and many live status/error messages use the same setting. Paths, filenames, stored job values and safety records are unchanged. Raw diagnostic logs, individual detailed error messages and macOS-owned Finder, SMB and Quick Look UI may remain in their original or system language. Dates and size formatting still follow system settings.

RC2: `docs/archive/NEU-2.0-RC2.txt` documents the update. The existing copy engine and application icon are byte-for-byte unchanged. 27 portable Swift tests passed; the native macOS build and GUI language-switch tests remain outstanding.

