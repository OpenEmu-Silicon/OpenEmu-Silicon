# Release process: what to change

Written after the 1.5.0 release, which took far longer than it should have. Each item is a problem we hit, and the change that removes it. The goal: the maintainer says "prep a release", the agent does everything up to drafts, and one later "ship it" publishes. Publishing stays with the maintainer (AGENTS.md rule 5).

## 1. No standing authority, so the agent asked or got blocked
- **Problem.** `/prep-release` and `/release-core` were deleted on 2026-10-14 (the AGENTS.md consolidation). Nothing says what to do when asked for a release. For 1.5.0 the agent asked before running `release.sh`, then the permission check blocked the run.
- **Change.** Restore a release skill. It carries standing permission for everything up to drafts: build, sign, notarize, push the release branch and tag, upload symbols, create drafts, merge release PRs in order. Add matching allow rules to settings (`Scripts/release.sh`, `gh release create --draft`, `gh pr merge` on release PRs) so the permission check does not interrupt. The skill ends at "drafts ready"; publishing and the final merges happen on one explicit "ship it".

## 2. Dependencies found one at a time
- **Problem.** Placeholder credentials, a Sparkle key on the wrong Mac, no Sentry login and a full disk each surfaced separately and late.
- **Change.** A `release-doctor` check, run first, reports everything missing at once: credential files (see the secrets-folder change), Sparkle key, Sentry auth, notarization profile, signing certificate, `gh` login, free disk space. Keep the Sentry token in the environment so it does not expire mid-release.

## 3. Manual version bump
- **Problem.** `release.sh` refuses to run until the plist is bumped by hand, which needed its own PR.
- **Change.** `release.sh` bumps `CFBundleShortVersionString` and `CFBundleVersion` itself, from the version argument and the appcast.

## 4. Release notes as a separate file
- **Problem.** The script needs `Releases/notes-X.md`, written by hand from a rough draft.
- **Change.** Generate the notes from the PRs merged since the last tag and put them in the draft release body, where the maintainer reviews them. The notes file becomes an internal build input.

## 5. The wrong DMG got tested
- **Problem.** A "test DMG" was built separately, by hand, with placeholder credentials. It was not what users would get.
- **Change.** Only the DMG attached to the draft release exists. The agent tests that exact file; the maintainer downloads the same file.

## 6. Cores handled by hand
- **Problem.** Finding changed cores, building 14, signing appcast items, uploading and ordering merges took many hours of manual steps.
- **Change.** One cores script: `detect-core-changes.py`, build, package, Sparkle-sign, write appcast items, attach to the draft cores release. Order rule in the skill: publish the cores release, then merge the appcast PR (the appcast URLs point at the release).

## 7. Issues left open after merges
- **Problem.** Fixed issues stayed open until noticed.
- **Change.** Require `Fixes #N` in PR descriptions so GitHub closes them on merge. The release step sweeps for any left over and comments on them.

## 8. Testing gaps
- **Problem.** No game for several systems (DS, Dreamcast, PSP, PSX, Genesis and others); much of the testing was improvised.
- **Change.** A standing checklist with one known-good game per system in a fixed test library, split into what the agent verifies (launch, menus, play, full screen, resume, close) and what only a human can (sound, keyboard, real controller, hardware rumble).

## 9. CI and machine friction
- **Problem.** A change to shared core code builds all 14 cores and starves the macOS runners. Required checks stalled, one job could not be re-run, and core builds filled the disk (about 35 GB cleaned up).
- **Change.** Cancel outdated runs, narrow what rebuilds on shared-code changes, and clean old build folders at the start of a release.

## 10. Several sessions competing for the screen
- **Problem.** Parallel sessions all needed computer use, and coordinating them cost time.
- **Change.** The release runs in one session. Other sessions only do code fixes during release prep.

## 11. CI checks: what matters for a release, and what only costs time
- **Problem.** The release PR changes only `appcast.xml`, the Homebrew cask and the version number, yet it waited over an hour for "Build (arm64)" and the unit tests to get a macOS runner. Those checks recompile an app that was already archived, notarized and tested. Merging the cores PR also started a full build of `main`, and stale runs from merged PRs stayed queued ahead of the ones we needed. The appcast lint failed on the cores PR only because its release was still a draft.
- **What actually matters for a release PR:**
  - the appcast lint (the top entry matches its published asset, the Sparkle signature is present, and the build number is the next one);
  - the DMG check the agent does itself (version and build, notarized, no placeholder credentials);
  - that the release the appcast points at is **published** and its files download.
- **Change.**
  - Make the order publish first, merge second: publish the cores release, then merge the cores PR; publish the app release, then merge the release PR. Merging first would offer an update whose download fails.
  - Run the heavy build and unit-test jobs only when app or core source changes. A PR that touches only `appcast.xml`, `Appcasts/` or `Casks/` should need only the lint and the credentials-and-sources checks. A required check that is skipped must count as passing, so such a PR is not blocked.
  - Cancel queued runs of merged or stale branches at the start of a release, and avoid opening unrelated PRs until the release is merged.
  - An admin merge over unfinished checks is acceptable for the release PR only when the diff is just those three files, the DMG is verified and the release is published. The agent asks the maintainer first and says so in the PR.

## Already done in the 1.5.0 cycle
- Real credentials live in one folder, `~/.openemu-secrets`, filled into worktrees and checked by `release.sh` (the secrets-folder PR).
- The Sparkle signing key is available on the release Mac.
