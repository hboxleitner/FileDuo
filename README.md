# FileDuo & CardCopy — Studio Edition

[Alle Apps / All apps](https://hboxleitner.github.io/)

## Aktueller Stand / Current status — 17.12.2026

| App | Mac App Store | GitHub-DMG / direct download |
|---|---|---|
| FileDuo | 3.1.1 (30151) — submitted for review / zur Prüfung eingereicht | 3.1 (30100) |
| CardCopy | 7.0.1 (126) — submitted for review / zur Prüfung eingereicht | 7.0 (75) |

**Noch nicht im App Store veröffentlicht / Not yet available in the App Store.** The current direct-download DMGs below are older, non-notarized versions. They are not the submitted Store builds. Both Store versions await manual release after approval.

**Source snapshot / Quellcode:** The repository still contains the previous 3.1 / 7.0 source snapshot until the exact final Mac build folder has been reconciled. Der aktuelle Mac-App-Store-Quellcode wird separat abgeglichen.

[FileDuo Support](https://hboxleitner.github.io/FileDuo/#support) · [CardCopy Support](https://hboxleitner.github.io/FileDuo/cardcopy.html#support) · [Privacy / Datenschutz](https://hboxleitner.github.io/FileDuo/privacy.html) · fileduo@gmx.de

## Studio screenshots / Aktuelle Screenshots

![FileDuo 3.1.1](docs/screenshots/store/fileduo-01-FileExplorer-Dunkel.jpg)

![CardCopy 7.0.1](docs/screenshots/store/cardcopy-01-CardCopy-Dunkel.jpg)

[Screenshots FileDuo and CardCopy](docs/screenshots/store/) — original UI, example paths and names anonymized.

---

## Bisheriger Direktdownload / Previous direct-download release

**Native macOS applications · Swift & SwiftUI · Apple Silicon & Intel · macOS 13+**

Konzept & Entwicklung / Designed and developed by **Hermann Boxleitner**, in Zusammenarbeit mit / in collaboration with ChatGPT by OpenAI.

Kostenlose private und gewerbliche Nutzung / Free for personal and business use. [Freeware-Lizenz / License](LICENSE.md) · [Datenschutz / Privacy](PRIVACY.md)

## Downloads

| Anwendung / Application | Universal DMG | SHA-256 |
|---|---|---|
| **FileDuo 3.1** (30100) | [Download](https://github.com/hboxleitner/FileDuo/releases/download/v3.1.0/FileDuo-3.1-Universal-Unnotarized.dmg) | [Prüfsumme / Checksum](https://github.com/hboxleitner/FileDuo/releases/download/v3.1.0/FileDuo-3.1-Universal-Unnotarized.dmg.sha256) |
| **CardCopy 7.0** (75) | [Download](https://github.com/hboxleitner/FileDuo/releases/download/v3.1.0/CardCopy-7.0-Universal-Unnotarized.dmg) | [Prüfsumme / Checksum](https://github.com/hboxleitner/FileDuo/releases/download/v3.1.0/CardCopy-7.0-Universal-Unnotarized.dmg.sha256) |

[Release 3.1.0](https://github.com/hboxleitner/FileDuo/releases/tag/v3.1.0) · [Alle Versionen / All releases](https://github.com/hboxleitner/FileDuo/releases)

**Hinweis / Note:** Die DMGs sind nicht Apple-notarisiert / The DMGs are not Apple-notarized. macOS may display a security warning. Only open a trusted download after verifying its checksum. Do not disable system-wide security protections.

## FileDuo — File Explorer

![FileDuo File Explorer](docs/screenshots/FileDuo-File-Explorer.png)

### File Transfer

![FileDuo File Transfer](docs/screenshots/FileDuo-File-Transfer.png)

### CardCopy integriert / Embedded

![FileDuo CardCopy](docs/screenshots/FileDuo-CardCopy.png)

## CardCopy — eigenständige App / Standalone

![CardCopy](docs/screenshots/CardCopy.png)

[About FileDuo](docs/screenshots/FileDuo-About.png) · [About CardCopy](docs/screenshots/CardCopy-About.png)

Screenshots: Originaloberflächen mit anonymisierten Beispieldaten / Original interfaces with anonymized example data.

## Deutsch
FileDuo verbindet File Transfer, den zweispaltigen File Explorer und CardCopy. CardCopy steht zusätzlich als eigenständige App zur Verfügung. Beide verwenden dasselbe CardCopyKit. Grundlage ist die vom Anwender erfolgreich getestete B11; Bedienung und Kopieralgorithmen sind unverändert.

- Dateiübertragung mit SHA-256-Prüfung, Überschreibschutz und Wiederaufnahme.
- Schneller Explorer mit Tabs, Favoriten, Mehrfachauswahl und Drag & Drop auf Ordner und freie Verzeichnisflächen.
- CardCopy mit Profilen, Historie, Berichten und separater Konfliktlogik.
- Lokale Datenspeicherung; keine zusätzliche Installation für den integrierten CardCopy-Tab.

**Achtung:** ⌘⌫ kann auf NAS-Laufwerken Dateien und ganze Ordner ohne Rückfrage endgültig entfernen, wenn kein unterstützter Papierkorb verfügbar ist. Bei Abbruch kann ein Ordner teilweise gelöscht sein. Unabhängige Backups behalten. Drag & Drop verschiebt nur innerhalb desselben Laufwerks; Ordner benötigen exklusives Umbenennen. ⌥ kopiert. Die Auftragssperre schützt nur kompatible Apps desselben Benutzers auf demselben Mac.

## English
FileDuo combines File Transfer, a dual-pane File Explorer and CardCopy. CardCopy is also available as a standalone application, using the same CardCopyKit. Based on user-tested B11; interaction and copy algorithms are unchanged. Features include verified transfers, no-overwrite protection, resume, tabs, favorites, multi-selection, native drag and drop, profiles and reports.

**Warning:** Command-Backspace on a NAS can permanently remove files and entire folders without confirmation when Trash is unavailable. An interrupted deletion may be partial. Keep independent backups. Automatic cross-volume moves are not supported; Option-drag copies. Folder moves require exclusive rename support. The shared operation lock only covers compatible apps under the same user on the same Mac.

## Installation & Build / Erstellung

DMG öffnen, die jeweilige App nach Programme ziehen. Vor dem Austausch laufende Aufträge beenden und die vorherigen Apps schließen. / Open the DMG and drag the app into Applications. Stop active jobs and quit older versions before replacing them.

To build from source on a Mac with full Xcode, run `./DMG-erstellen.command`. Both native test suites must pass. The command creates exactly two Universal DMGs plus SHA-256 checksums in a fresh `Distribution/Build-…/` folder. No suite DMG. By default, builds are ad-hoc signed and not notarized.

Verify the downloaded DMG alongside its `.sha256` file with `shasum -a 256 -c <filename>.sha256` in Terminal (replace `<filename>` with the DMG filename).

## Development / Entwicklung

FileDuo 3.1 is based on user-tested B11. CardCopy 7.0 is shared through CardCopyKit. [Changelog](CHANGELOG.md) · [Architecture](docs/ARCHITECTURE.md) · [Release notes](RELEASE.md) · [Historical notes](docs/archive/)

© 2026 Hermann Boxleitner. Publicly viewable source; not an open-source license. See [LICENSE.md](LICENSE.md).
