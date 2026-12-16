# Release policy

The user selected **releases after validated playable changes, with no fixed calendar**, on December 16, 2026.

| Change | When it ships | Channel |
| --- | --- | --- |
| Gameplay, AI, controls or graphics | After the affected game and package checks pass | Preview first |
| Installer, launcher or update fixes | After focused package/startup checks pass | The affected channel |
| Urgent launch or update failure | A tested higher-version hotfix promptly | The affected channel |
| Documentation and repository maintenance | Publish the documentation or tooling change | No new game download |
| Stable milestone | After the checks and a documented human playtest | Stable, by deliberate approval |

GitHub validation runs on pushes and pull requests. It does **not** publish installers, create release tags, sign feeds or promote previews. The release signing key stays on the maintainer's Windows computer.

## Release gates

1. Commit the relevant source on `main`, push it, and obtain a successful **Validate Windows release** check for the package's source commit.
2. Build the player when gameplay changed. For a packaging-only release, use a previously verified player and record its declared build reference. Build the launcher and installer from clean relevant inputs.
3. Keep the installer's adjacent `.release.json` build receipt. It binds the exact installer bytes, package version/channel, relevant source fingerprint and payload manifest. This is a packaging record, not proof of a reproducible Unity build.
4. Verify the actual package and the affected playable behavior. Record that evidence in a validation receipt tied to the same installer hash and source fingerprint. Do not mark checks as passed simply because a build succeeded. Stable releases additionally need explicit approval and human playtest notes.
5. Publish through `Tools/PublishWindowsUpdate.ps1`. It checks the package, version progression, channel, source, tag, evidence and CI result before uploading. Only a matching public installer may be advertised by the signed channel feed.

The hosted Windows checks cover the signed update client, isolated updater worker, release preflight and Markdown. They do not build Unity or prove gameplay balance, frame rate, tutorial quality or human enjoyment. Game changes still need their appropriate Unity/simulation/package checks and playtesting.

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

There was no workflow, webhook or scheduled publisher. Releases were published after source commits; the long gap before the current installer update contained no missing gameplay release. The audit added validation and pre-publication safeguards rather than a calendar schedule or automatic stable promotion.

See [automatic updates and publishing](AUTOMATIC_UPDATES.md), [installer details](../Installer/README.md), and [release history](https://github.com/life423/tablefront/releases).
