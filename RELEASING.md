# Publishing DevStretch

The tag workflow builds a universal macOS 14+ ZIP, signs it and its update feed using Sparkle, creates a GitHub release and deploys the feed to GitHub Pages. No Apple Developer account is used. Ad-hoc signing does not confer Apple trust or notarization. Sparkle verifies future updates against the public key in the installed app. It cannot establish trust in the initial download.

## Before the first tag

1. Publish the local repository as [LookedPath/DevStretch](https://github.com/LookedPath/DevStretch) with public visibility and `origin` pointing to that repository. Commit and push the source, Xcode project, Package.swift, Package.resolved, scripts and `.github/workflows/release.yml` to the default branch. Check `git status` for untracked files. Do not commit keys.
2. In **Settings → Pages**, select **GitHub Actions** as the source. This workflow owns the entire Pages site. Use a dedicated repository if that site already hosts other content. Keep its HTTPS URL stable. In **Settings → Environments → github-pages**, allow deployments from tags matching `v*`. Restrict creation and deletion of release tags to trusted maintainers using a tag ruleset. Only release trusted, reviewed commits.
3. On the maintainer Mac, use an authenticated GitHub CLI with repository admin access. Run `./scripts/setup_updates.sh` from the checkout. Verify the destination when prompted. The script creates or reuses a dedicated Sparkle Keychain entry, then configures the repository Actions secret `SPARKLE_PRIVATE_KEY` and variable `SPARKLE_PUBLIC_KEY`. It refuses to overwrite an existing configuration. The private key is exported to a temporary owner-only file and removed on exit. Never put it in a workflow variable, command argument, release asset or commit.
4. Keep an encrypted backup of the Keychain entry. The account name is `DevStretch-OWNER/REPOSITORY` with the exact spelling from origin. To export directly to protected storage, use `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account "DevStretch-OWNER/REPOSITORY" -x /path/on/encrypted/storage/DevStretch.private-key`. Losing this key can force existing users to reinstall manually. Never regenerate it for a monthly release. If setup is interrupted, finish the missing setting using the same key. The public value is available via the same command with `-p` instead of `-x PATH`.

## Release a version

Use `vYYYY.MM.N` with a zero-padded month. Each month starts at `.1` and subsequent releases increment by one. For example, `v2026.12.1` is followed by `v2026.12.2` and January starts at `v2027.01.1`. The workflow rejects skipped or repeated numbers and older months. The app displays the version without the v. Sparkle compares numeric bundle builds such as `2027.1.1`. The two-digit CFBundleVersion revision allows up to 99 releases per month.

### Write the release notes

Before tagging, always commit a plain-text `releases/vYYYY.MM.N.txt`. The same text is shown in both the GitHub release and Sparkle's in-app update window, so write it once for people who use the app. Without this file, GitHub publishes a technical commit list and Sparkle shows only a brief generic message.

- **Audience and tone:** Non-technical, plain, and friendly. Use short sentences that explain what changed and what was fixed from the user's point of view—what they will notice and where to find it (for example, "Settings → Schedule"). Describe bugs by their symptom (for example, "The menu bar countdown could show the wrong time after waking your Mac"), not their internal cause.
- **What to leave out:** Class, function, file, or variable names; internal terms (state machine, publisher, snapshot, grace period, observer, refactor); commit hashes, PR or issue numbers; test, build, or CI changes; and internal-only changes with no user-visible effect.
- **Format:** Plain text only—no Markdown headings, links, or code formatting, because Sparkle displays the file as-is. Use `-` bullets.
- **Structure** (following `releases/v2026.12.4.txt`):
  1. A one-sentence summary starting with `DevStretch YYYY.MM.N …`.
  2. A `New features:` section (omit if there are none), with each bullet written as `Name: what it does and where to find it`.
  3. A `Fixes & improvements:` section, with each bullet explaining what used to go wrong and what happens now.
  4. The closing two lines:
     - `Already using DevStretch? Choose Check for Updates… in the menu bar.`
     - `Installing for the first time? Open DevStretch-vYYYY.MM.N.dmg, drag DevStretch into Applications, eject the disk image, and launch the app from Applications. Requires macOS 14 or later on Apple Silicon or Intel.`
- **Example:**
  - Bad: "Fixed silent cache update in updateTimerLifecycle() so objectWillChange fires."
  - Good: "The menu bar countdown now stays in sync with the dropdown after your Mac wakes from sleep."

Before tagging, read the file back as a user: would someone who has never seen the code understand every line?

```sh
# releases/v2026.09.1.txt must exist and be committed (see above)
swift test
python3 -m unittest discover -s scripts
git status
git push origin main
git tag -a v2026.09.1 -m "DevStretch 2026.09.1"
git push origin v2026.09.1
```

Replace the example tag with the intended month. Wait for both workflow jobs to succeed before pushing another tag. The workflow verifies the version is newer than the latest stable release and checks the previous release's update-channel.txt to catch key or URL changes. It publishes only the latest full update in appcast.xml, so older installations can update directly. Keep the release assets public. The .sha256 file verifies ZIP integrity, not developer identity.

## First-install disk image

If the release has no DMG, package the exact app from the published ZIP. In a clean checkout of the release tag, replace the example tag below and run the commands on macOS.

```sh
export RELEASE_TAG=v2026.12.2
mkdir -p build
gh release download "$RELEASE_TAG" --pattern "DevStretch-$RELEASE_TAG.zip*" --dir build
(cd build && shasum -a 256 -c "DevStretch-$RELEASE_TAG.zip.sha256")
ditto -x -k "build/DevStretch-$RELEASE_TAG.zip" build
./scripts/build_dmg.sh
gh release upload "$RELEASE_TAG" "build/DevStretch-$RELEASE_TAG.dmg" "build/DevStretch-$RELEASE_TAG.dmg.sha256"
```

## Verify and recover

- Download the DMG and its .sha256 file. Verify the checksum, then open the image and drag the app to Applications. The DMG contains the same ad-hoc signed app as the ZIP. Sparkle uses the ZIP exclusively.
- Download the published ZIP and checksum into the same folder and run `shasum -a 256 -c DevStretch-v2026.09.1.zip.sha256`. After extraction run `codesign --verify --deep --strict DevStretch.app`.
- Check that the Pages URL ending in /appcast.xml returns the exact signed XML asset from the latest release. Do not edit or reformat it. The Pages site serves the feed at this path, without a homepage.
- Install the first release in Applications. Check for updates there, then test an actual upgrade with the next tag. Test both CPU types where available. Builds made without RELEASE_TAG are disconnected from production updates.
- If only Pages failed, fix its deployment permissions and rerun the failed job while the staged artifact is available (seven days). Do not replace an already published ZIP. If necessary deploy the original signed appcast.xml from the latest release unchanged, or publish a newer tag.

See [Sparkle's publishing guide](https://sparkle-project.org/documentation/publishing/) and [GitHub's Pages workflow guide](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages).
