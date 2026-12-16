# Release policy

The user selected **releases after validated playable changes, with no fixed calendar**, on December 16, 2026, and then explicitly chose **automatic preview publication when all checks pass**. Stable promotion still requires deliberate approval and documented human playtesting.

| Change | When it ships | Channel |
| --- | --- | --- |
| Gameplay, AI, controls or graphics | Automatically after the source, simulation, build and actual-package gates pass | Preview |
| Installer, launcher or update fixes | Automatically after the same pipeline and affected package/startup checks pass | Preview; stable remains deliberate |
| Urgent launch or update failure | A tested higher-version hotfix promptly | Preview automatically; stable by deliberate approval |
| Documentation and repository maintenance | Publish the documentation or tooling change | No new game download |
| Stable milestone | After the checks and a documented human playtest | Stable, by deliberate approval |

GitHub validation runs on pushes and pull requests with read-only repository permissions. A separate dispatch-only workflow validates an exact draft package on an ephemeral hosted Windows user. GitHub requires its short-lived package-job token to have `contents:write` to see private drafts; that job uses it only to read release/assets and contains no release, tag or feed publication commands. Installer/game child processes receive neither that token nor a signing key. A trusted local controller creates the preview candidate, checks the hosted result, publishes the verified draft and invokes the existing publisher to sign its preview feed. The release signing key stays on the maintainer's Windows computer, outside both Git and hosted CI.

## Release gates

1. Commit the relevant source on `main`, push it, and obtain a successful **Validate Windows release** check for the package's source commit.
2. Classify shipping inputs against the accepted preview baseline. Documentation, tests, build/publisher maintenance, evidence and the signed feed itself do not cause a new download. Run all seven isolated shared-rule simulation suites against the candidate source and shipped policy; retain fresh reports outside the clean publishing checkout.
3. Build the production Windows player through the isolated Unity batch build, then build the launcher and installer from clean relevant inputs. A packaging-only release may reuse a player only with verified payload/source continuity and its declared build reference; a build receipt alone does not establish that continuity.
4. Keep the installer's adjacent `.release.json` build receipt and complete payload manifest. They bind exact installer bytes, package version/channel, source fingerprint, pinned public key and payload. Record the built player's package version as `declaredPlayerVersion`. These are packaging records, not proof of a reproducible Unity build.
5. Upload an immutable draft preview candidate and dispatch **Validate preview package** for its exact current-main source, version, tag and hashes. On a fresh hosted Windows user, install the exact production installer silently, compare every installed payload file, verify registration/enrollment and launcher shortcuts, run the actual installed game through a headless battle sample, and uninstall the owned test installation. Only a passing job may emit the matching validation receipt. The signing key never enters this workflow.
6. Recheck the exact run attempt, receipt, source, tag and all draft assets locally before publishing the draft. Publish through `Tools/PublishWindowsUpdate.ps1` with the same artifact and `-Resume`. Its package, version, channel, source, tag, evidence and CI checks remain mandatory. Only the matching public installer may be advertised by the signed preview feed. Stable releases additionally need explicit approval and human playtest notes.

The ordinary **Validate Windows release** job covers the signed update client, isolated updater worker, release preflight, Markdown, canonical-source candidate selection, draft/publication gates, version/recovery decisions and isolated fixtures for trusted-controller installation. Those tooling checks alone cannot authorize a game release. The additional simulations, Unity build and exact-package workflow establish their recorded automated behavior. Headless execution does not establish graphical/input usability, rendered frame rate, tutorial comprehension, gameplay balance or human enjoyment. Human/group playtesting remains necessary for stable promotion and product-quality decisions.

## Automatic publisher operation

The controller and configuration live outside the development checkout. It accepts only canonical `life423/tablefront` pushes to `main`, waits for the latest successful source-validation attempt and publishes only preview. It does not register a self-hosted Actions runner or execute pull-request jobs on the signing computer. Local builds run in isolated source copies; production installer/game execution belongs on hosted Windows rather than the user's active desktop.

The heartbeat checks readiness; it is not a fixed release calendar. Automatic signing/publication requires this Windows computer to be awake, signed in and online with its local key and GitHub authentication available. Hosted checks may finish while the computer is unavailable; delivery waits until the local controller resumes. The controller must leave pending candidates and immutable artifacts recoverable, and must not repeat a release for a feed-only commit.

**Verified December 16:** the installed controller completed private-candidate validation and local signing preflight. [Hosted package verification](https://github.com/life423/tablefront/actions/runs/49911947181) passed all 11 checks: silent install, all 192 shipped file hashes, registration, update enrollment, native launcher shortcuts, the actual installed game's headless battle and complete uninstall. The battle recorded 4,307 samples, 28 units and 30 seconds of advancing simulation. Seven fresh simulation suites passed; the production Unity build reported zero errors or warnings. The packaging retry reused that verified player only after checking unchanged shipping inputs and recording its original build reference. Both private test drafts were removed afterward.

The device-only hourly heartbeat is active on the maintainer's Windows PC. It runs the fixed, reviewed controller outside the development checkout. Stable remains deliberate. No public game release or feed update was needed for this publisher-only work: preview remains 0.7.1 and stable remains 0.2.1. Public promotion/feed mutation safeguards are covered by mocked release and publisher tests; this maintenance verification deliberately stopped before public delivery. Headless checks do not replace human playtesting.

Interactive installer/bootstrap checks belong on an isolated test desktop. The user reported repeated windows from a stress test; do not run visible test loops on the user's active desktop.

## Version and channel rules

Every changed installer gets a greater numeric package version. `0.7.2` and `0.7.2.0` compare equally; changing only a `preview.N` tag does not deliver a new update. Documentation edits do not advance the installed version or rewrite the feed.

Preview and stable are separate channels. GitHub's **Latest** label currently points to stable **0.2.1**; **0.7.1 preview** is the current experimental download. A newer preview is not a reason to mark it stable. The README has one current preview installer link, and each historical release page describes its own payload.

## Interrupted publication and hotfixes

The signed feed is the automatic-delivery switch. Retain the previous valid feed until the new public asset and its hash are verified. Never overwrite a mismatching release asset or move an existing tag to make a retry pass.

Use `-Resume` only for the same source, tag, channel and exact artifact. Inspect an uncommitted feed or an unpushed feed commit before recovery; never reset unrelated work or force-push. The publisher reports recovery steps when it cannot safely resume automatically.

Installed versions do not roll back when a feed is reverted. If a shipped package is faulty, publish a higher numeric hotfix containing the corrected or last known good game payload. A client already stuck in a pending failed install may need the fixed installer manually; a successful manual repair supersedes its old pending record. Do not describe retry-forward recovery as automatic rollback.

## December 16 audit

The audit found 12 published releases: ten previews and two stable releases. All 12 tags matched their source references, all tagged sources were ancestors of `main`, and all 13 published payload checksum entries matched GitHub's asset digests. The current preview's signed feed matched its installer URL, size and SHA-256. Historical note cleanup preserves those tags, flags and payloads.

At the start of that audit there was no workflow, webhook or scheduled publisher. Releases had been published after source commits; the long gap before the current installer update contained no missing gameplay release. The audit first added validation and pre-publication safeguards. The user's subsequent instruction adds automatic previews with the gates above; it does not authorize automatic stable promotion.

See [automatic updates and publishing](AUTOMATIC_UPDATES.md), [installer details](../Installer/README.md), and [release history](https://github.com/life423/tablefront/releases).
