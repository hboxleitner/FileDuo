CardCopy 7.0 RC1 – macOS 13+ (Intel / Apple Silicon)
Release Candidate für private Tests; bewährte 6.3 behalten.

1. ZIP entpacken, Terminal im Ordner öffnen.
2. Falls nötig: xcode-select --install
3. Im Hauptordner des FileDuo-Buildpakets: ./DMG-erstellen.command
   Erzeugt FileDuo und CardCopy als zwei Universal-DMGs im gemeinsamen Distribution/Build-…-Ordner.
4. ./Testen.command führt lokale automatische Tests mit über 3000 Testdateien aus.
   Die Tests wurden hier noch nicht unter macOS ausgeführt.

DMG öffnen und CardCopy.app auf Programme ziehen. Die Standard-Signatur ist ad-hoc,
nicht für reibungslose öffentliche Verteilung geeignet. Optional beim Build:
DEVELOPER_NAME='Eigener Name' BUNDLE_ID='de.eigene-domain.cardcopy' SIGN_IDENTITY='Developer ID Application: ...' NOTARY_PROFILE='...' ./DMG-erstellen.command (im Hauptordner)
Nur eigene gültige Apple-Zertifikate und eingerichtetes notarytool-Profil verwenden.

Neue Funktionen: Deutsch/Englisch nach bevorzugter Systemsprache, Über-Fenster,
ursprünglich generiertes Icon, lokale Wiederaufnahme für Aufträge ab Version 4.3.
Zum Fortsetzen dieselben Quellen in gleicher Reihenfolge und dieselben Ziele wählen.
Bereits bestätigte Dateien werden erneut anhand SHA-256 verglichen. Fehlende Ziele
werden erneut kopiert; bei veränderten Dateien wird sicher abgebrochen. Ein neuer
Auftrag überspringt SHA-256-identische Dateien in Ziel I oder II. Nur echte Namenskonflikte werden nach Ziel II umgeleitet.
Automatisches Ziel II: Neben dem Zielordner Fotos entsteht bei Konflikten Fotos_II.
Existierende Ordner werden wiederverwendet. SHA-256-identische Dateien in Ziel I sowie in Ziel II
(auch nummerierte Varianten) werden übersprungen; andere Inhalte werden nummeriert.
Ziel II ist ausschließlich automatisch. Abschlussmeldungen zeigen vorhandene Dateien.
Bei Auswahl eines Laufwerksstamms empfiehlt sich ein Unterordner als Ziel.
Ältere Aufträge mit abweichendem manuellem Ziel II können nicht fortgesetzt werden.
Keine Wiederaufnahme alter 3.x-Aufträge. Keine automatische Löschung/Auswerfung.
Ordnerstruktur bleibt erhalten. Systemdateien werden ausgelassen, Symlinks und
Sonderdateien abgelehnt. SHA-256 prüft Dateiinhalt, nicht alle Metadaten.
Protokolle und Wiederaufnahmeinformationen: ~/Library/Application Support/CardCopy.
Quellen und Ziele während der Arbeit nicht verändern oder abziehen.

Vor öffentlicher Freigabe: Markenrecherche, Anbieterangaben, endgültige Lizenz,
Datenschutzhinweise und Signierung/Notarisierung abschließen. Entwicklername Boxi
ist ein Platzhalter und kann beim Build geändert werden. Testmatrix: Intel und
Apple Silicon, macOS 13 und neuere Versionen, externe SSD/HDD, APFS/exFAT,
volle Datenträger, Abbruch, erneutes Fortsetzen, mindestens 3000 Dateien und große
Videos, Konflikte, nicht erreichbare Quellen. Originale und Backups behalten.
Swift-Syntax und Shell-Syntax geprüft; keine macOS-Kompilierung oder Ausführung
in dieser Umgebung. Keine abschließende Sicherheitsprüfung oder Rechtsfreigabe.

5.0 Beta: Analyse der Kopierplanung und automatischer Start nach Speicherplatzprüfung.
Die Analyse ist keine reine Vorschau: bei Konflikten kann _II bereits angelegt werden.
Planwerte sind Schätzungen; während des Kopierens wird erneut auf Konflikte geprüft.
Ordner per Drag & Drop auf die Quellliste oder Zielzeile ziehen. Profile speichern
Quell- und Zielpfade. Historie enthielt in 5.0 die letzten 200 abgeschlossenen oder regulär
abgebrochenen Aufträge, mit tatsächlich neu gespeicherten Bytes und Bericht.
CSV: UTF-8, Semikolon, Zeitstempel und Ereignistext. Export über die App oder Historie.
Pause wirkt zwischen Lese-/Schreibblöcken, nicht während blockierender Systemaufrufe.
Lesefehler: maximal zwei Wiederholungen pro Leseoperation, danach sicherer Abbruch.
Benachrichtigungen erfordern macOS-Berechtigung. Hell/Dunkel folgt der Systemeinstellung.
SHA256-index.json: persistente, lokale Suchhinweise (bis 50.000 Einträge, danach
Rücksetzung); Metadaten dienen nur zur Vorauswahl. Ein Treffer wird stets frisch
per SHA-256 bestätigt. Kein globaler Inhaltsvergleich und kein garantierter Speedup.
Bei abruptem Prozessende kann die letzte Historienzeile bzw. Indexaktualisierung fehlen;
Wiederaufnahmejournal und vorhandene Dateien bleiben davon unabhängig.

6.0 Beta: Neue native Seitenleiste mit Kopieren, Quellen & Ziele, Profilen,
Historie, Berichten und Einstellungen. Fortschritt und Abbruch bleiben während
laufender Aufträge in allen Ansichten verfügbar. Darstellung System/Hell/Dunkel
wird gespeichert. Kopierengine (Worker), Testfälle, App-Icon, Bundle-ID sowie
Speicherkeys aus 5.0 unverändert. Kein echtes Liquid Glass (macOS 13 kompatible
SwiftUI-Materialien). Keine neue Kapazitätsanzeige je Quelle. Dashboard zeigt
reale vorhandene Zähler statt Beispieldaten. macOS-GUI und Build noch nicht getestet.

6.3 Beta: Native SwiftUI glassEffect and glass/glassProminent button styles
when built with macOS SDK 26 or newer and running on macOS 26 or newer.
Older SDKs build the classic UI; older macOS versions automatically fall back.
Settings: switch native glass off at any time. Reduce Transparency also selects
the classic interface. Content panels remain readable with regular materials.
No actual macOS build or rendering test performed here. Worker unchanged.

6.3: Analyse zählt identische Dateien zwischen Quellen separat und kalkuliert
Speicherbedarf ohne diese Kopien. Vor dem Überspringen wird die tatsächliche
Zieldatei erneut per SHA-256 geprüft. Fehlt sie oder stimmt sie nicht mehr überein,
wird der Auftrag sicher abgebrochen und kann neu geplant/fortgesetzt werden.
Ziel II zeigt den Ordnerstatus; Abschlussdialog enthält die tatsächlichen Zahlen.
Vergleich wie bisher innerhalb des relativen Pfades, keine globale Suche.
6.3: Cross-source duplicates are counted separately during analysis and excluded
from required storage. Actual destination content is rechecked before skipping.
If the expected match disappears, the job stops safely and can be resumed.

6.3: Option „Ordner _II immer anlegen“ standardmäßig aktiv. Identische Dateien
werden weiterhin übersprungen. Historie speichert höchstens fünf interne
TXT/CSV-Berichtspaare; ältere werden automatisch gelöscht. Einzelnes oder
gesamtes Löschen nach Bestätigung. Externe CSV-Exporte und Resume bleiben erhalten.
Protokoll beginnt mit VERSION CardCopy 7.0 RC1 und enthält den Ziel-II-Pfad.

RC1 Build-Fix: lipo-Eingabedatei vor -verify_arch; Architektur- und Plist-Prüfung vor DMG-Erstellung; redundante Void-Zuweisung entfernt. Kopierengine unverändert.
