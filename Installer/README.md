# Windows installer

The current experimental playtest uses [**Tablefront-Setup-v0.7.0.exe**](https://github.com/life423/tablefront/releases/download/v0.7.0-preview.2/Tablefront-Setup-v0.7.0.exe), a single Windows installer. It includes Bridge Gambit, order planning, positional combat, the four skirmish maps and the six-task tutorial. See the [0.7.0 release record](../Docs/RELEASE_v0.7.0.md). It installs the complete x64 Unity player to `%LOCALAPPDATA%\Programs\Tablefront`, preserving an existing custom install directory on upgrade, and creates an entry in Windows Installed apps. It needs no administrator access and never installs Unity or the .NET SDK.

Choose **Install** on the single **Install Tablefront** confirmation page, then **Play** when setup finishes. **Close** leaves the game installed for later. Desktop and Start menu shortcuts are created automatically; either can open the game later. The December 16 refresh is installer-only; the 0.7.0 game payload is unchanged.

Both shortcuts and the finish-page **Play** button launch **StartTablefront.exe**. Do not retarget them to `Tablefront.exe`: the launcher supplies the explicit Windows application identity required by the [startup fix](../Docs/STARTUP_FIX.md). Play starts the launcher directly during interactive setup; silent setup never launches the game. No auto-updater or code signing was added.

Uninstall removes installed files and installer-created shortcuts. It does not delete settings in Unity's LocalLow directory. Quit an installed running copy before reinstalling or upgrading; Setup does not force-close the game. A separately running portable copy can still trigger Unity's single-instance warning.

## Build

Use [Inno Setup 7](https://jrsoftware.org/inno-setup/downloads) or a compatible 6.7+ compiler. `BuildInstaller.ps1` accepts an explicit compiler path for portable installations. Build the Windows Unity player, then compile the launcher with `Tools/BuildLauncher.ps1` before packaging:

```powershell
.\Tools\BuildLauncher.ps1 -BuildDirectory 'C:\Builds\Tablefront'
.\Installer\BuildInstaller.ps1 -BuildDirectory 'C:\Builds\Tablefront' -OutputDirectory 'C:\Releases' -Version '0.7.0'
```

The compiler is a developer tool only. Players need only the resulting setup EXE. The script requires every runtime folder and excludes Unity's backup directory, build provenance and debug symbols. `AppId` in `Tablefront.iss` must stay stable for future upgrades. Increase the version and rebuild the installer when the game changes. The default version is **0.7.0**, and the launcher startup fix is preserved.

## Verification

The December 16 [lifecycle verification](../TestResults/simplified-installer-verification.json) used an isolated variant changing only AppId, default directory, default Start menu group and desktop shortcut name. Clean install and same-version reinstall each matched all **190 payload hashes**. QA shortcut suppression worked; reinstall restored both default shortcuts, retained the custom directory and gave both shortcuts the correct launcher target and working directory. Silent installs never launched the game. Uninstall removed the QA payload, registration and shortcuts while preserving an unrelated file. The user's existing 0.2.1 installation, game payload and desktop shortcut were preserved.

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

For isolated silent testing, assert there is no existing installation registration for the stable AppId before running Setup. A different `/DIR` alone does not isolate the uninstall registry. `/MERGETASKS="!desktopicon,!startmenuicon"` disables both shortcut tasks; `/NOICONS` alone does not disable the desktop task. Always pass `/NORESTART` and do not enable the finish-page launch during automated QA. Check the exact QA uninstall path before running its uninstaller.

Installer technology: [Inno Setup](https://jrsoftware.org/inno-setup).
