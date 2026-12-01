---
name: release
description: Prepare an OpenEmu-Silicon release end to end, up to draft releases and a draft PR the maintainer reviews. Covers scoping the changes, updated cores, the app DMG, release notes with contributor credit, and the hand-off. Never publishes. Usage: /release [version]
---

# Release

Prepare a full release: review what changed, release any updated cores, build the notarized app DMG, and leave everything as drafts. The maintainer reviews the drafts, tests the DMG from the draft release, and publishes.

## Hard rule

**Never publish a GitHub Release.** No `gh release edit --draft=false`, no changing a draft or pre-release to published. Going live is the maintainer's action (AGENTS.md rule 5). Never print or paste a credential, token or key. Never sign in to anything for the maintainer; ask them to.

Everything before publishing is allowed without asking again: building, signing, notarizing, pushing the release branch and tag, uploading symbols to Sentry, creating **draft** releases and PRs, merging bug-fix PRs whose checks pass. Tag pushes trigger no workflow here.

## Step 0: Check the release Mac first

Run `PATH="$HOME/Library/Python/3.9/bin:$PATH" ./Scripts/release-doctor.sh` from the main checkout. It is read-only, never prints a secret, and reports every gap at once: `gh` login, Developer ID certificate, notarytool profile, real credential files, that the Sparkle key derives the public key in `SUPublicEDKey`, Sentry scopes (`project:write`, `project:releases`) with a default org and project, free disk space (about 30 GB), the branch, and the build numbers. Fix everything it lists before building.

Where things live: the real credential files are saved in `~/.openemu-secrets` by `Scripts/save-secrets.sh` and filled into checkouts automatically; never replace a real file with its template. The Sparkle private key is in the login keychain (service `https://sparkle-project.org`, account `ed25519`); never print it. Sentry settings are in `~/.sentryclirc`.

## Step 1: Scope what changed

List everything merged since the last app tag and what is still open.

```bash
LAST=$(git tag --sort=-version:refname | grep -E '^v[0-9]' | head -1)
gh pr list --repo OpenEmu-Silicon/OpenEmu-Silicon --state merged --search "merged:>DATE_OF_$LAST" --limit 200 --json number,title,author,body,closingIssuesReferences
gh pr list --repo OpenEmu-Silicon/OpenEmu-Silicon --state open
```

Check the open PRs and the issues that PRs say they fix. When a release-blocking bug turns up, fix it (branch, PR, adversarial review, test in the real app, merge when required checks pass). Do not ask first. Close the issues a merged PR fixed, with a comment.

## Step 2: Cores

```bash
python3 Scripts/detect-core-changes.py   # which cores changed since the last cores release
```

For each changed core (and new ones): bump the core version, build and package (`Scripts/package-core.sh`, `Scripts/core.sh`), check the zip loads, and Sparkle-sign the zip (`Scripts/update_core_appcast.py ... --sign-zip`). Cores ship as a separate **pre-release** named `cores-vX.Y.Z` ("Emulation Cores vX.Y.Z"), so the main releases list stays clean. Create it as a **draft** with all zips attached, and open one PR with the version bumps and appcast items. The appcast items point at that release's URL, so the release must be published before that PR merges. The app DMG contains no cores.

## Step 3: Version

`release.sh` sets `CFBundleShortVersionString` and `CFBundleVersion` in `OpenEmu/OpenEmu-Info.plist` itself (the build number is the highest `sparkle:version` in `appcast.xml` plus one), and refuses to run if `appcast.xml` already has the version. Only confirm the version number with the maintainer; there is nothing to bump by hand.

## Step 4: Release notes

Write `Releases/notes-VERSION.md` (a build input, gitignored). It becomes the appcast description, the draft release body and the release PR body. Format, in this order:

1. The Discord banner paragraph (copy it from the last release body).
2. One short intro sentence.
3. **A `## ` heading and a short paragraph for each major change.** A new core or system, a new mode (such as Big Picture), a new file format family, or a feature that spreads across many systems (such as RetroAchievements) each get their own section, not a bullet. Plain language, what it does for the player, and any limits.
4. `## Also new`: bullets for smaller features.
5. `## Bug Fixes`, then `## Removed` / `## Changes You Should Know About`, then `## Known Issues`.
6. `## Thank you`: one line naming every credited contributor and reporter.

Only `## ` headings, `-` bullets, `**bold**` and plain paragraphs render in the appcast (`Scripts/update_appcast.py`). No `###`, no tables, no Markdown links; write bare URLs.

### Contributor credit rule

Credit everyone, not just bug reporters. For every merged PR since the last tag:

- **Code:** if the PR author is not `nickybmon`, add `(thanks @author, #N)` to that item. Also credit anyone named in a PR body (for example "starts from the work in #830 by X") and `Co-authored-by` trailers that are people. Never credit an AI trailer.
- **Bug reports:** read the PR body and `closingIssuesReferences` for `Fixes #N` / `Closes #N` / `Related to #N`, then `gh issue view N --json author`. If the reporter is not `nickybmon`, add `(thanks @reporter, #N)` to the fix's bullet.
- Several people on one item: `(thanks @a, #1; @b, #2)`.
- Fixes that came from Sentry telemetry or the maintainer's own testing have no one to credit; omit it.
- Do not claim a fix you did not verify. If an issue is still open, list it under Known Issues instead.

## Step 5: Build and draft

From the main checkout, on `main`, up to date, with only the plist bump changed:

```bash
cd <main checkout> && PATH="$HOME/Library/Python/3.9/bin:$PATH" ./Scripts/release.sh VERSION Releases/notes-VERSION.md
```

It takes 15 to 25 minutes. It archives, re-signs, notarizes, staples, builds the DMG, uploads symbols to Sentry, registers the Sentry release, updates `appcast.xml` and the Homebrew cask with the EdDSA signature, pushes `chore/release-vVERSION` and the `vVERSION` tag, creates a **draft** release with the DMG, and opens a **draft PR**. Run it in the background and wait for it; do not poll.

If it stops, nothing is published. Read the end of the log, fix the cause (see Common failures), and run it again.

## Step 6: Verify the drafts

- The draft release `vVERSION` exists, has the DMG attached, and its body is the notes.
- Mount the DMG: version and build are right; `spctl -a -vv` says Notarized Developer ID; none of the placeholder strings (`YOUR_DEV_PASSWORD`, `YOUR_DEBUG_PASSWORD`) appear in the binary.
- The release PR changes only `appcast.xml`, `Casks/openemu-silicon.rb` and `OpenEmu/OpenEmu-Info.plist`.
- The draft cores release (if any) has every zip, with sizes matching the appcast `length`.
- Restore files the DMG script touched (`git checkout -- Scripts/dmg-assets/background.png`), and put the main checkout back on `main` when done.

Do not test the DMG for the maintainer unless they ask. They test the file from the draft release.

## Step 7: Hand off

Tell the maintainer, in plain language: where the drafts are, what is in them, anything unverified, and the order. **Publish first, merge second.** The appcast entries point at the published release files, so merging an appcast PR before its release is public offers an update that fails to download, and the appcast lint fails.

1. The maintainer tests the DMG from the draft release.
2. The maintainer publishes the cores draft (if any). Then merge the cores PR.
3. The maintainer publishes the app release. Then merge the release PR; that is the moment the Sparkle update goes live.

When the maintainer says a step is done, check that the release is public and its files download (`curl -sIL` returns 200), then do the merge.

## Which CI checks matter for a release PR

The release PR and the cores PR change only appcasts, the cask and the version. Do not wait on the heavy build and unit-test jobs for them: they recompile an app that is already archived, notarized and tested, and they can sit in the macOS runner queue for over an hour. What matters: the appcast lint passes (after the release is published), the Sparkle signature is present, the build number is the next one, and the DMG checks in Step 6 passed. If only the heavy jobs are unfinished, ask the maintainer whether to merge as admin (`gh pr merge N --merge --admin`); say in the PR why. Never bypass a failing appcast lint.

The build workflow now has a `Detect app changes` job: a pull request that touches only appcasts, the cask, docs, markdown at the top level, `Releases/`, or version numbers in the app plist skips the app build, unit tests and headless checks, so the release PR needs only the fast checks. Any other change builds as before. If the detector itself fails, the builds run. When a PR is not eligible and the macOS runners are backed up, the same admin-merge rule above applies.

To keep the queue short: at the start, cancel queued runs of merged or stale branches (`gh run cancel`), avoid unrelated PRs until the release is merged, and expect a full build of `main` after each merge.

After the app release is published and the release PR is merged, update the Homebrew tap: `./Scripts/update-tap.sh VERSION`. It checks the published DMG against the live appcast and commits the new version and checksum to `OpenEmu-Silicon/homebrew-openemu-silicon`. Run it only after publishing, since the cask downloads the published DMG. (The old `Casks/openemu-silicon.rb` in this repo is still updated by `release.sh`, for people who tapped the old way.)

After the merges: switch the main checkout back to `main`, close the issues the release fixed, and sweep for any left open.

## Common failures

| Symptom | Cause | Fix |
|---|---|---|
| `release.sh` stops: placeholders | credential file is the template | fill from `~/.openemu-secrets`; ask the maintainer if empty |
| Sentry upload: 403 | token lacks `project:write` | new token with `project:write`, `project:releases`, `org:read`, plus org and project in `~/.sentryclirc` |
| `CFBundleVersion mismatch` | plist not bumped to the next appcast build | set the build number to highest `sparkle:version` plus 1 |
| `must run from main` | wrong branch | switch to `main` |
| Core updater 404, or appcast lint fails | appcast PR merged or checked while its release was still a draft | publish the release first, then merge or rerun the lint |
| Release PR waits over an hour on Build | macOS runners backed up | see "Which CI checks matter"; cancel stale queued runs; admin merge only with the maintainer's yes |
