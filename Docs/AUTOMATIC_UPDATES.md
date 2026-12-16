# Automatic Windows updates

Install the [0.7.1 Windows preview](https://github.com/life423/tablefront/releases/download/v0.7.1-preview.1/Tablefront-Setup-v0.7.1.exe) once to enable updates. Older installers cannot acquire the updater by themselves.

Opening the desktop or Start menu shortcut starts the game immediately. An enrolled installation checks its channel's signed feed in the background, downloads a newer installer, and installs it after the game closes. Opening Tablefront during installation waits for it to finish and then starts the current version. No match is force-closed and setup does not restart Windows or reopen the game after an unattended update. Offline or failed download checks leave the existing game playable and retry on the next launch.

Stable and preview channels are separate. The current 0.7.1 installer enrolls in **preview**; the older stable 0.2.1 release is not silently upgraded into experimental gameplay. The 0.7.1 package adds the updater to the unchanged 0.7.0 game payload. Automatic updating requires the registered per-user installation; a portable source/build copy does not modify the installed game.

## Trust and recovery

The runtime pins the repository's RSA public key. The signed record binds the app, Windows x64 platform, channel, numeric release version, exact GitHub asset URL, byte length and SHA-256. Feed and payload limits, HTTPS-only GitHub redirects, deadlines, unique staging files and a second hash check precede execution. An unsigned or altered record/download cannot authorize setup. This is update authentication; the Windows EXE itself is not Authenticode signed.

The updater and game launcher share a global, per-user, per-install mutex, including across Windows sessions. Updates wait for the matching game process to exit and hold the mutex through setup completion. The changing launcher/runtime executes from a content-addressed user cache. The small `StartTablefront.exe` protocol-1 bootstrap stays in place during automatic installation, avoiding a file lock if someone double-clicks while setup runs. Waiting cached runtimes hand off to the newly installed runtime before starting the game. A future change to that frozen bootstrap protocol requires an explicitly installed bootstrap migration.

A signed pending record, verified installer and local setup log remain until installation succeeds and the expected installed version is confirmed. The next launch repairs an interrupted update from those retained files, including when the installed runtime is missing. A successful manual installation supersedes the old recovery record; a newer version or explicit channel switch cannot be replaced by an obsolete pending update. This recovery has fixture and installer lifecycle coverage; it is not a claim of atomic rollback during power loss or disk failure.

Updater state lives in `%LOCALAPPDATA%\Tablefront\Updates\<install-path hash>`. The latest repair installer is retained, older downloaded installers are removed after success, and small cached runtimes may remain. Settings/progress in Unity's LocalLow directory are not deleted. Uninstalling removes installed files, shortcuts and channel enrollment; dormant cache files are retained.

## Automatic preview publication

The user chose automatic previews after all release checks pass. The local trusted controller accepts shipping changes on `life423/tablefront` `main`, waits for the latest successful **Validate Windows release** source check, runs all seven shared-rule simulation suites against the candidate's actual runtime source and shipped policy, and builds the production Unity player, launcher and installer in isolated working directories. Documentation, tests, publisher/build maintenance, evidence and feed-only changes do not cause a game download. The initial accepted baseline records the reviewed existing payload without inventing a receipt for an older release.

The controller creates a draft prerelease containing the exact installer, `build-receipt.json`, `payload-manifest.json` and checksum asset. The manifest lists each relative payload path, byte length and SHA-256. Its JSON file hash and the build receipt's canonical payload-manifest digest are separate bindings. The receipt also declares the built player's application version as `declaredPlayerVersion`, which need not equal a reused player's installer package version and is separate from the Unity Editor version.

The dispatch-only [preview-package workflow](../.github/workflows/validate-preview-package.yml) runs **Validate preview package** on ephemeral hosted Windows. It requires its dispatch SHA and checked-out source to match current `main`; verifies the draft's preview status, exact target, installer/manifest hashes, source fingerprint and build receipt; and then installs the exact production AppId under a fresh hosted test user. It compares every payload hash, rejects extra payload files, checks version/channel enrollment, bootstrap protocol and launcher-based shortcuts, and runs the actual installed player with `-batchmode -nographics -tablefront-benchmark`. A fresh completion record must show the declared player version, live units, samples and more than 20 seconds of advancing simulation without a pause or runtime exception. The owned installation is uninstalled in cleanup. The script refuses local and self-hosted execution before any installer/game command.

Only a successful exact run attempt can produce the artifact-bound `validation.json`. The local controller rechecks that attempt, receipt, current source and unchanged draft assets before publishing the preview draft. It then uses the existing release publisher with the identical artifact and `-Resume` to sign and push the preview feed. The ordinary source workflow remains read-only. GitHub hides private drafts from read-only job tokens, so only the dispatch workflow's exact-package job receives short-lived `contents:write`; it performs release/asset reads and has no release, tag or feed publication commands. Its token is removed from installer/game child environments. Neither hosted workflow receives the private signing key.

The installed controller and configuration are outside the repository under `%LOCALAPPDATA%\TablefrontPreviewPublisher`. Isolated work and recovery state use the short `%USERPROFILE%\.tfp` root by default to avoid Windows path-length failures during Unity package import; `InstallAutomaticPreview.ps1 -WorkingRoot` can select another absolute directory outside the source checkout. The background heartbeat processes ready work; releases do not follow a fixed calendar. This computer must be awake, signed in and online for local building/signing/publication, with its signing key and GitHub authentication available. A hosted check finishing while it is unavailable waits for the next local run. Stable is blocked in the automatic controller and still requires deliberate approval plus human playtesting.

**Verification checkpoint:** all seven portable simulation suites passed in a disposable source copy: 280 checks and 80 completed frozen-policy rollouts, with the development checkout's historical reports unchanged. Local pure-data checks cover the hosted script's path guards, interop compilation and refusal to execute locally. Actual hosted candidate execution, controller activation and end-to-end draft/publication/feed verification remain pending at this checkpoint. Do not claim automation is enabled from these component checks alone. The headless battle is game/package evidence; it is not rendered-performance, visual/input or human-playtest evidence.

## Manual release publishing

Every changed installer needs a larger numeric version, including installer-only revisions. Increment `0.7.1` to `0.7.2` (or use a fourth numeric component); changing only a GitHub `preview.N` tag does not advance the updater version. The installer metadata and signed feed use this package version independently of Unity's internal game version.

Keep the durable signing key outside Git. This computer stores it at `%LOCALAPPDATA%\Codex\Signing\Tablefront-Updates\private-key.xml`; only the public key is checked in at `Tools/Updates/PublicKey.xml`. Back up the private key securely before changing computers. Losing it requires a manual trust-key migration; do not generate a different key for a normal release.

1. Commit and push the reviewed source on `main`. Wait for **Validate Windows release** to pass on that source commit. Relevant build inputs must be clean, including untracked files.
2. Build the Windows Unity player after gameplay changes. For packaging-only changes, use a verified existing player. Record its declared reference with `-PlayerBuildSource` when packaging; this is not a reproducible-build attestation.
3. Run `Tools/BuildLauncher.ps1 -BuildDirectory <player folder>`.
4. Run `Installer/BuildInstaller.ps1 -BuildDirectory <player folder> -OutputDirectory <release folder> -Version 0.7.2 -Channel preview`. Pass `-CompilerPath` if needed. This writes matching metadata and an adjacent `Tablefront-Setup-v0.7.2.exe.release.json` receipt binding the artifact, payload, source inputs and key.
5. Verify the exact installer and affected playable behavior. Create a validation receipt with the matching version, channel, installer hash and source-input fingerprint, current UTC validation time, explicit scope and real evidence references. Commit any repository evidence; documentation/evidence-only advancement is permitted when the relevant input fingerprint still matches the build's source.
6. Run the publisher. Package, source, key, version progression, tag and CI checks happen before any release upload. The signed feed is written only after the public asset matches:

```powershell
.\Tools\PublishWindowsUpdate.ps1 `
  -InstallerPath 'C:\Releases\Tablefront-Setup-v0.7.2.exe' `
  -Version 0.7.2 -Channel preview -ReleaseTag v0.7.2-preview.1 `
  -NotesFile 'C:\Releases\notes.md' `
  -ValidationReceiptPath 'C:\Releases\validation.json'
```

The build sidecar is required; `-BuildReceiptPath` can select it explicitly. The validation receipt has `schema:1`, `application:"tablefront"`, `version`, `channel`, `installerSHA256`, `sourceInputsSHA256`, `validatedUtc`, `scope` (`gameplay` or `packaging`), and nonempty `checks` references. Its `passed` and `playableVerified` booleans must be true based on actual verification. Automated preview receipts also bind `sourceCommit`, the canonical `payloadManifestSHA256`, JSON-file `payloadManifestFileSHA256`, and exact `ciRunId`/`ciRunAttempt`, with `validationMode:"automated-preview"`. Stable also requires `stableApproved:true` and nonempty `playtestNotes`. A successful hosted tooling check alone does not establish playable or stable readiness.

Use `-Resume` only for an existing release whose tag, channel and exact assets match. Identical signed feeds are left byte-for-byte unchanged. If a feed commit exists locally but was not pushed, inspect its feed-only diff and reconcile `main` before recovery; never reset unrelated work or force-push. See the [release policy](RELEASE_POLICY.md) for timing and hotfix rules.

The existing 0.7.1 release predates these build receipts. Its public asset/feed hashes were independently verified; do not invent a receipt or republish its numeric version to retrofit the new process. The stronger gates apply to future packages.

Use `stable` only for an intentionally approved stable release. Neither the signing key nor GitHub credentials ship to players. GitHub release notes should have one installer link, short install instructions and a few player-facing changes. GitHub already supplies the release title, so do not repeat it as a body H1. The publisher rejects repeated download links and requires the single link to match that release's installer. Keep verification, architecture and historical detail in linked documentation.

## Verification

Run `Tools/Updates/TestUpdateClient.ps1` and `TestUpdaterIntegration.ps1` for background verification. The tests use isolated fixture games, test keys and registration; they do not play or update the user's installed game. Installer lifecycle QA additionally verifies the full payload and automatic-install guards with an isolated AppId. Evidence is recorded in `TestResults/updater-*.json`.

The ordinary hosted **Validate Windows release** job also runs release/Markdown checks and the automatic publisher's candidate, draft/publication-gate, version/recovery and controller-installation fixture suites. The latter use synthetic GitHub responses, temporary source repositories and ephemeral test keys; they do not publish a release or execute a production installer/game. Their evidence is distinct from the candidate's seven shared-rule simulations and the dispatch-only exact-package workflow.

`TestBootstrap.ps1` opens native waiting dialogs and now refuses to run without `-AllowVisibleWindows`. Use an isolated test desktop, or run it only when the user explicitly requests visible testing. Do not run popup stress loops on the user's active desktop. During the December 16 stress checks, the user reported these repeated test dialogs; all test processes were stopped and the absence of remaining updater windows was verified. They came from temporary test copies, not the user's unchanged 0.2.1 installation.

Native screen/input review remains limited by the desktop-control helper startup error 267. The updater waiting window and installer buttons have not been visually inspected in this session. Real launch/cache handoff and unattended installer behavior are verified separately by the recorded executable/fixture checks.
