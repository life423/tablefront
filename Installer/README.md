# Windows installer

The current experimental preview uses [**Tablefront-Setup-v0.7.1.exe**](https://github.com/life423/tablefront/releases/download/v0.7.1-preview.1/Tablefront-Setup-v0.7.1.exe), a single Windows installer. Package 0.7.1 adds automatic updates to the unchanged 0.7.0 Unity game: Bridge Gambit, order planning, positional combat, four skirmish maps and the six-task tutorial. See the [0.7.0 gameplay release record](../Docs/RELEASE_v0.7.0.md). It installs the complete x64 player to `%LOCALAPPDATA%\Programs\Tablefront`, preserving an existing custom install directory on upgrade, and creates an entry in Windows Installed apps. It needs no administrator access and never installs Unity or the .NET SDK.

Install 0.7.1 once: choose **Install** on the single **Install Tablefront** confirmation page, then **Play** when setup finishes. **Close** leaves the game installed for later. Desktop and Start menu shortcuts are created automatically; either can open the game later. Future updates download in the background and install after the game closes. Offline play remains available. This installer explicitly enrolls in the **preview** channel; stable 0.2.1 is not silently moved into experimental gameplay.

Both shortcuts and the finish-page **Play** button launch **StartTablefront.exe**. Do not retarget them to `Tablefront.exe`: the launcher preserves the explicit Windows application identity required by the [startup fix](../Docs/STARTUP_FIX.md). Play starts the launcher directly during interactive setup; silent setup never launches the game. Signed update records authenticate future downloads; the Windows setup EXE itself is **not Authenticode signed**. See [automatic update architecture, recovery and publishing](../Docs/AUTOMATIC_UPDATES.md).

Uninstall removes installed files, installer-created shortcuts and update enrollment. It leaves settings in Unity's LocalLow directory and dormant update cache files. Quit an installed running copy before a manual reinstall or upgrade; automatic updates wait for the game to close. Setup does not force-close the game. A separately running portable copy can still trigger Unity's single-instance warning.

## Build

Use [Inno Setup 7](https://jrsoftware.org/inno-setup/downloads) or a compatible 6.7+ compiler. `BuildInstaller.ps1` accepts an explicit compiler path for portable installations. Build the Windows Unity player, then compile the launcher with `Tools/BuildLauncher.ps1` before packaging:

```powershell
.\Tools\BuildLauncher.ps1 -BuildDirectory 'C:\Builds\Tablefront'
.\Installer\BuildInstaller.ps1 -BuildDirectory 'C:\Builds\Tablefront' -OutputDirectory 'C:\Releases' -Version '0.7.1' -Channel preview
```

The compiler is a developer tool only. Players need only the resulting setup EXE. The script requires every runtime folder and excludes Unity's backup directory, build provenance and debug symbols. It packages the protocol-1 bootstrap, updater runtime and installed-version metadata with the player: **192 payload files** in this build. `AppId` in `Tablefront.iss` must stay stable for future upgrades. The defaults are package version **0.7.1** and channel **preview**. Every changed installer needs a larger numeric package version, including installer-only revisions; changing only a GitHub preview tag is insufficient. Follow the [publishing workflow](../Docs/AUTOMATIC_UPDATES.md#publishing-a-game-update) to publish the installer and its signed channel feed.

The publisher rejects H1 headings in a release body because GitHub already displays the release title. The duplicate body title on the hosted stable 0.2.1 release was removed. `RELEASE_NOTES.md` remains a versioned archive; supply a separate release body without an H1 to the publisher.

## Verification

The 0.7.1 update package has **58 passing checks**: [27 update-client checks](../TestResults/updater-client-tests.json), [12 worker integration checks](../TestResults/updater-integration-tests.json), [7 bootstrap checks](../TestResults/updater-bootstrap-tests.json) and [12 installer lifecycle checks](../TestResults/updater-installer-tests.json). These cover update authentication, isolated launch/apply/recovery behavior and installer lifecycle; they do not establish gameplay quality or native visual usability.

Installer QA used a fresh identity replacing every production GUID occurrence, including the setup mutex, uninstall registration, enrollment and guard queries, plus unique default directory, Start menu group and desktop name. Manual install, automatic same-version reinstall and manual repair each matched all **192 payload hashes** in a custom directory containing spaces and Unicode. Both shortcuts were verified through native `IShellLinkW`. Enrollment recorded preview and DWORD bootstrap protocol 1; automatic reinstall preserved `ManualInstallId`, while manual repair rotated it.

Automatic reinstall succeeded while a read-sharing handle blocked writes/deletion of the installed bootstrap. Fresh automatic installation, wrong directory, mismatched channel, missing bootstrap and unsupported protocol were rejected; the latter four left installed hashes, write times and registry unchanged. Uninstall removed the isolated payload, registration, enrollment and shortcuts while preserving an unrelated file. The actual user's stable 0.2.1 registration, enrollment, desktop shortcut and all installed file hashes remained unchanged. No QA game process was observed during silent setup; the record states the limits of process polling.

Native visual/input review remains unavailable because the desktop-control helper failed with invalid working-directory error 267. The production AppId was not installed by these checks, and **Play** was not clicked. The Ready and Play/Close pages at 100%, 150% and 200% display scaling, keyboard navigation and both finish actions remain unverified.

### Historical 0.7.0 simplified installer

The December 16 [0.7.0 lifecycle verification](../TestResults/simplified-installer-verification.json) used an isolated variant changing only AppId, default directory, default Start menu group and desktop shortcut name. Clean install and same-version reinstall each matched all **190 payload hashes**. QA shortcut suppression worked; reinstall restored both default shortcuts, retained the custom directory and gave both shortcuts the correct launcher target and working directory. Silent installs never launched the game. Uninstall removed the QA payload, registration and shortcuts while preserving an unrelated file. The user's existing 0.2.1 installation, game payload and desktop shortcut were preserved.

The release binary was not installed by these checks, and **Play** was not clicked. Native visual/input verification remains unavailable because the Computer Use helper failed with invalid working-directory error 267. Remaining checks are the Ready and Play/Close pages at 100%, 150% and 200% display scaling, keyboard navigation and both finish actions. The records below cover the original 0.7.0 package and older versions.

The [0.6.0 to 0.7.0 upgrade](../TestResults/maneuver-installer-verification.json) passed with all 190 payload hashes matching, correct per-user registration and launcher-based desktop/Start menu shortcuts. The [installed player initialized on the RTX 5070](../TestResults/maneuver-native-startup.json); native screen/input verification was unavailable. The historical records below describe their own versions.

Historical 0.3.2 evidence has **208 passing checks**: [50 control-group](../TestResults/control-groups-runtime.txt), [59 updated tutorial/control](../TestResults/controls-tutorial-runtime.txt), [17 recovery](../TestResults/tutorial-target-recovery.txt), [57 mechanics](../TestResults/groups-mechanics.txt) and [25 tactical](../TestResults/groups-tactics.txt), including repeated target loss, destroyed-HQ recovery and target camera visibility. The [four-size layout matrix](../TestResults/groups-layout-matrix.json) records 16 captures with no reported TMP overflow. The [Windows player build](../TestResults/groups-build-report.json) succeeded with zero errors and warnings, reporting 107,330,060 bytes in 9.915 seconds. These checks do not establish installer packaging or native launch; fresh upgrade and native-launch evidence is recorded separately when available. The previous version's checks below are historical.

### Historical 0.4.0 upgrade

The [0.3.2 to 0.4.0 upgrade](../TestResults/premium-installer-verification.json) passed with all 190 payload hashes matching, correct per-user registration, and launcher-based desktop/Start menu shortcuts. Silent setup did not launch the game. The actual desktop icon then opened the installed player, whose scene initialized without runtime exceptions or shader errors. A read-only native screenshot at 2560×1440 showed the new art during tutorial task 3 of 6. No native gameplay input was sent. See [native startup](../TestResults/premium-native-startup.json).

### Historical 0.3.2 upgrade

The [0.3.1 to 0.3.2 upgrade](../TestResults/groups-installer-verification.json) now also passes: all 190 installed payload hashes match, registration displays 0.3.2, and desktop/Start menu links use StartTablefront.exe with the correct working directory. Silent Setup did not launch the game. The actual desktop shortcut subsequently launched the installed player and scene initialization completed without runtime exceptions or shader errors. The player shut down normally before its window could be captured, so the 0.3.2 native screen is not claimed as visually verified. No native gameplay input was sent. See [native evidence](../TestResults/groups-native-startup.json).

### Historical 0.3.1 upgrade

The 0.3.1 [Windows player build](../TestResults/controls-build-report.json) succeeded with zero errors and warnings. The [0.3.0 to 0.3.1 upgrade](../TestResults/controls-installer-verification.json) completed successfully, all **190 installed payload hashes** matched, registration displayed **0.3.1**, and desktop/Start menu shortcuts targeted **StartTablefront.exe** with the correct working directory. Silent Setup did not launch the game. Opening the actual desktop shortcut then produced a responding native window with completed scene initialization and zero runtime exceptions or shader errors; a read-only screenshot showed the tutorial's first task. No native gameplay input was sent. See [native startup](../TestResults/controls-native-startup.json). The user installation was preserved and upgraded; it was not uninstalled during these checks. Historical install/reinstall/uninstall verification follows separately.

### Historical 0.3.0 upgrade

The **0.2.1→0.3.0 upgrade** succeeded, all190 installed payload hashes matched the new build, registration displayed0.3.0 and both desktop/Start menu links targetedStartTablefront.exe. Launching the actual desktop shortcut produced a responding native window, completed scene initialization with no runtime exceptions, and the new title menu was visually inspected. No native gameplay input was sent. See [upgrade evidence](../TestResults/tactical-installer-verification.json) and [native startup](../TestResults/tactical-native-startup.json). The following preserves the original installer lifecycle verification; the user's installed game was not uninstalled during upgrade testing.

### Historical 0.2.1 lifecycle

Verified on November 22, 2026 using Inno Setup 7.1.1 x64:

- Clean per-user install and same-version reinstall succeeded in a unique QA folder whose path contained spaces.
- All **190 shipped payload files** matched the original player build by SHA-256 after both installs.
- Unity backup files, provenance JSON and debug symbols were absent.
- Windows uninstall registration pointed to the QA install, with version 0.2.1.
- The installed Start menu shortcut targeted `StartTablefront.exe` with the install folder as its working directory.
- Silent installation skipped the finish-page game launch.
- Uninstall removed the QA payload, Start menu shortcut and uninstall registration.
- The existing desktop shortcut was unchanged throughout QA. The desktop task was disabled during isolated testing to preserve it; its target shares the same launcher declaration as the verified Start menu shortcut.

See [the machine-readable result](../TestResults/installer-verification.json) for installer hash and size. This verifies packaging and lifecycle, not a new gameplay test. The native wizard's visual layout and desktop-icon creation were not interactively verified. A Computer Use preview attempt did not expose a targetable wizard window; automated install/reinstall/uninstall completed successfully. The setup EXE is not code signed.

The shortcut task page is hidden and both tasks default to selected. `UsePreviousTasks=no` prevents a prior task choice from silently removing shortcuts on a later ordinary install; the task IDs remain available for QA overrides.

For isolated silent testing, replace every production GUID occurrence in a QA source copy and use unique directories and shortcut names. Assert that the new QA identity has no existing registration before running Setup; do not install the production AppId during lifecycle QA. A different `/DIR` alone does not isolate the uninstall registry. `/MERGETASKS="!desktopicon,!startmenuicon"` disables both shortcut tasks; `/NOICONS` alone does not disable the desktop task. Always pass `/NORESTART` and do not enable the finish-page launch during automated QA. Check the exact QA uninstall path before running its uninstaller.

Installer technology: [Inno Setup](https://jrsoftware.org/inno-setup).
