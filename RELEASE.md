# GitHub release preparation (RC3)

1. Run `Tests/Tests-ausführen.command` on macOS and complete `Tests/TESTPLAN.md` on disposable local, QNAP and Synology data. Retain the last known working 1.8.0 B1 and B16 builds.
2. Build the universal DMG. Verify both architectures, code signature, actual DMG payload and SHA-256. If a Developer ID and notary profile are available, use the existing `SIGN_IDENTITY` and `NOTARY_PROFILE` settings and verify the resulting image. Otherwise clearly label the binary an unnotarized test build.
3. Create a repository chosen by its owner. Commit source, build script, tests, README and version history. Do not commit `Distribution`, local profiles, recovery journals, credentials, signing certificates or test NAS paths. Select a license explicitly before public release; this package does not assume one.
4. Capture actual native screenshots with disposable sample paths after successful GUI testing. Do not use mock-ups as evidence of tested functionality.
5. Create a prerelease tag `v2.0.0-rc3` for the tested RC3 build; attach the verified DMG and `.sha256` file. Do not label RC3 a stable final release. A final version may use `v2.0.0` only after release criteria are met.
6. To use the manual app update checker, enter the public `owner/repo` in its dialog. It checks the latest stable GitHub release only, not prereleases. No default repository is configured.

No GitHub repository, license, public release, credentials, signing account or actual DMG was created in this environment.

Before public release, check the FileDuo name for conflicts and confirm licensing. The legacy bundle identifier is retained for compatibility; any future change requires a tested migration.

RC3 release gate: verify switching DE/EN in both modes, persistence after relaunch, tooltip text, cleanup and rename dialogs, and layout at minimum window width. Check screenshots in both languages before publication.
