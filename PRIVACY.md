# Datenschutz / Privacy

## Deutsch

Ansprechpartner für das Projekt: Hermann Boxleitner ([GitHub-Projekt](https://github.com/hboxleitner/FileDuo)).

FileDuo und CardCopy bearbeiten Dateien auf den vom Anwender gewählten lokalen oder verbundenen Laufwerken. Bei NAS-Nutzung werden Daten entsprechend dem Auftrag über das Netzwerk übertragen. Die Anwendungen enthalten nach dem vorliegenden Quellcode keine Werbe- oder Telemetriedienste und benötigen kein Benutzerkonto. Pfade, Profile, Historie, Prüfsummen, Berichte, Wiederaufnahme- und Einstellungsdaten können lokal gespeichert werden. Diese können personenbezogene Angaben enthalten. Bei geschlossener App können lokale Daten manuell entfernt werden; dabei können Einstellungen und die Möglichkeit zur Wiederaufnahme verloren gehen. Keine aktiven Aufträge löschen oder verändern.

CardCopy nutzt in der eigenständigen App `~/Library/Application Support/CardCopy/`, im integrierten Tab `~/Library/Application Support/FileDuo/CardCopy/`. FileDuo nutzt seine eigenen lokalen Einstellungen und Auftragsdaten. Beide Apps teilen eine lokale Auftragssperre. Der optionale manuelle Release-Check von FileDuo kontaktiert die GitHub-API für das gewählte Repository. Beim Aufruf von GitHub-Links, Downloads oder optionaler Apple-Notarisierung gelten die Datenschutzbedingungen des jeweiligen Anbieters. GitHub Issues sind öffentlich: keine persönlichen Pfade, vertraulichen Protokolle oder Zugangsdaten veröffentlichen.

## English

Project contact: Hermann Boxleitner ([GitHub project](https://github.com/hboxleitner/FileDuo)).

The applications process files on user-selected local or connected volumes. NAS jobs transfer files over the network as directed by the user. The supplied source contains no advertising or telemetry service and does not require an account. Paths, profiles, history, hashes, reports, resume information and preferences may be stored locally and may contain personal information. Local records may be removed while the apps are closed, but settings and resumability may be lost. Do not remove or alter active jobs.

Standalone CardCopy stores records under `~/Library/Application Support/CardCopy/`; embedded CardCopy uses `~/Library/Application Support/FileDuo/CardCopy/`. FileDuo keeps its own local settings and job records. Both apps share a local operation lock. FileDuo's optional manual release check contacts the GitHub API for the chosen repository. GitHub links, downloads and optional Apple notarization are subject to the respective provider's privacy terms. GitHub issues are public: do not disclose personal paths, confidential logs or credentials.
