# Tablefront 0.7.1 — Automatic Windows updates

[Download the Windows preview installer](https://github.com/life423/tablefront/releases/download/v0.7.1-preview.1/Tablefront-Setup-v0.7.1.exe).

Install this version once to enable future automatic updates. Setup keeps the simplified **Install → Play** flow and creates desktop/Start menu shortcuts. This package adds the update system to the unchanged 0.7.0 game; the maps, tutorial, bridge mission and neural policy were not rebuilt or retrained.

## Player behavior

The game starts immediately. Its updater checks the signed preview feed in the background, downloads an available newer version, and installs it after the game closes. It does not close a match or restart Windows. If opened during an update, Tablefront waits, then hands off to the updated runtime and opens the game. Offline checks and rejected downloads leave the installed game playable. Existing 0.2.1 installations and older launchers need this one-time installer to gain the feature; stable installations are not silently moved into the preview channel.

The release page shown by the user also had its repeated title removed. GitHub's canonical title remains, with no H1 inside the v0.2.1 release body; downloads, assets and stable/latest status were preserved. The publishing script now rejects body H1s to prevent repeating that mistake.

## Validation

| Suite | Passing cases | Evidence |
| --- | ---: | --- |
| Signed metadata, version, channel, network and staged download | 27 | [Client tests](../TestResults/updater-client-tests.json) |
| Actual worker with isolated signed installer/game fixtures | 12 | [Worker integration](../TestResults/updater-integration-tests.json) |
| Actual bootstrap, startup identity and cached-runtime handoff | 7 | [Bootstrap integration](../TestResults/updater-bootstrap-tests.json) |
| Isolated full Inno installer lifecycle and automatic-install guards | 12 | [Installer lifecycle](../TestResults/updater-installer-tests.json) |
| **Total** | **58** | |

The client rejects altered or wrong-key signatures, unknown/duplicate JSON fields, mismatched app/platform/channel, wrong URLs, unsafe redirects, bad hashes, incomplete downloads and size violations. Worker checks exercise active-game deferral, simultaneous workers, failed setup after version metadata changed, offline repair from the retained signed installer, tamper rejection, newer manual installations, manual channel changes and manual repair receipts.

The bootstrap test reads the dummy game's actual Windows startup information to verify `LumenWorkshop.Tablefront` and `STARTF_TITLEISAPPID`. Repeated launches keep one game. The old cached runtime waiting during apply hands off to the changed installed runtime without executing its instrumented stale game-launch code. Stress testing caught a real Windows cache-pointer sharing/visibility race; the fix retries shared reads briefly and avoids rewriting an unchanged pointer. The deterministic 200 ms pointer-gap case passes, as do three final seven-case rounds with 120 repeated launcher starts. These executable fixtures exercise the launcher protocol; they are not a fresh Unity gameplay test.

Installer QA verifies all **192 shipped files** by SHA-256, native Unicode shell-link targets and working directories, channel/protocol enrollment, preserved custom location, and no-launch silent behavior. Automatic reinstall succeeds while the installed bootstrap is held open against writing. Fresh automatic installs, wrong directories/channels, missing bootstrap and incompatible protocol are rejected before file changes. Manual install IDs are created, preserved by automatic updates and rotated by manual repair. QA uninstall removes its payload, shortcuts and registration/enrollment while preserving an unrelated file. The user's existing 0.2.1 files, registration and desktop shortcut were preserved.

The setup EXE compiles without warnings using Inno Setup 7.1.1; launcher/runtime use the Windows .NET Framework compiler. No Unity rebuild or training ran. The 688 gameplay checks belong to the earlier 0.7.0 release and were not rerun for this packaging feature.

After publication, the actual .NET Framework update client fetched the public signed preview feed, verified it using the key embedded in the packaged runtime, downloaded the public installer through GitHub's redirects, and checked its full byte length and SHA-256. The same installed version offered no update. This background check did not execute the installer or open desktop windows. [Live feed evidence](../TestResults/updater-live-feed.json).

## Limits and publishing

The desktop-control helper cannot start (`os error 267`). The visible installer and waiting dialog were not visually/input inspected; fixture tests exercised their surrounding launch/coordination behavior. The user reported repeated visible test dialogs during stress testing. Tests were stopped, no updater windows remained, and the bootstrap suite now requires an explicit visible-testing flag for an isolated or user-requested session. Installer process observation used path-scoped polling after WMI trace access was denied. Repair tests cover failed/interrupted application with retained signed state, not arbitrary power loss, disk failure or atomic rollback.

Read [automatic update behavior, trust, recovery and publishing](AUTOMATIC_UPDATES.md). The launcher pins a durable RSA public key and verifies signed metadata plus the installer's size/hash. This does not add Authenticode signing to the Windows EXE. Stable and preview feeds are separate, and every changed installer must increment the numeric package version.
