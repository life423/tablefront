# Tablefront working agreements

- For release work, read `Docs/RELEASE_POLICY.md` and `Docs/AUTOMATIC_UPDATES.md`. The user chose releases after validated playable changes, with no fixed calendar. Keep stable promotion deliberate and supported by human playtesting.
- Use the release publisher and its package/validation receipts. Do not bypass source, version, channel, tag or CI checks, replace mismatching public assets, or move a published tag. Documentation changes do not need a game download or feed/version change.
- Keep one primary installer download link in each player-facing page or release description. GitHub supplies the release title; do not repeat it as a body H1. Put technical detail in linked documentation and preserve a release's actual version and payload.
- Keep the update signing key outside the repository and hosted CI. Do not upload it or print it. The checked-in public key is sufficient for validation.
- Do not run visible popup/stress tests on the user's active desktop. The user was interrupted by repeated updater test windows on December 16. Prefer hosted or background checks; use an isolated desktop or an explicitly requested visible test for `TestBootstrap.ps1 -AllowVisibleWindows`.
- Preserve the startup-fix identity and launcher-based shortcuts. Do not point desktop shortcuts directly to `Tablefront.exe`.
