# Prism Safari Updater

This optional Apple silicon helper builds the latest stable Prism source with **Prism for Safari** and the **Safari controls in Settings → Browser integration**. Run it when you want to update. It installs no background service.

## Using the helper

Keep Prism in `/Applications/Prism.app`. Finish active downloads, open **Prism Safari Updater** and choose the action it offers.

| Button | When it appears | What it does |
| --- | --- | --- |
| **Update** | A newer stable release is available | Builds the new version with both Safari features |
| **Restore Safari** | The current release is missing either feature | Rebuilds that release with both features |
| **Rebuild** | Both features are present on the latest release | Optionally recreates the same version from source |

Use **Update** in this helper for future releases. Prism’s built-in **Restart & update** installs the official binary, which can remove both custom features. If you used it, open the helper and choose **Restore Safari**. The helper never downgrades a newer installation.

Allow several minutes for compilation. The helper leaves Prism running during the build, tests the replacement, backs up the existing app, asks it to quit normally, exchanges the two app bundles and opens Prism. macOS may ask for Keychain or App Management approval.

Check **Prism → Settings → Browser integration → Safari**. The **Safari Settings** button opens the extension pane. If needed, enable Prism for Safari, grant access to the desired sites and turn on **Capture file links** in the toolbar popup. See [what gets captured](../README.md#what-gets-captured).

## Build the helper once

Use an Apple silicon Mac with macOS 14 or newer, Xcode and its command line tools, a valid Apple Development identity, a recent [GitHub CLI](https://cli.github.com/) at `/opt/homebrew/bin/gh` or `/usr/local/bin/gh`, and at least 8 GB of free space. GitHub CLI verifies the public release without signing in. Use a full Git checkout so the build can read the two pinned revisions.

```sh
git clone --single-branch --branch feat/macos-safari-updater https://github.com/stkhwu/prism-download-manager.git
cd prism-download-manager
extension/safari/updater/build.sh
```

Move the resulting **Prism Safari Updater.app** from the printed path into your Applications folder. An optional argument to `build.sh` chooses a new output directory. If you have several certificates, set `APPLE_SIGNING_IDENTITY` to the name or fingerprint of the certificate used for the existing extension. Keep the locally signed helper private. Other users should build their own copy. Rebuild the helper when you renew your certificate or update the Safari changes.

## How it works

1. Read [the official feed](https://github.com/FortoGraphy/prism-download-manager/releases/latest/download/latest.json) and verify the publisher-signed version comment using Prism’s pinned updater key. Before checking out source, [verify the GitHub attestation](https://cli.github.com/manual/gh_attestation_verify) for the original manifest against Prism’s release workflow, repository ID, tag and exact commit.
2. Apply the Safari changes sealed into the signed helper. [overlay.py](overlay.py) compares the original 1.4.6 tree with the Safari feature commit. It merges compatible edits into later versions and adds the translations and lockfile entry separately. Conflicts stop the update. No moving fork branch is downloaded at update time.
3. Fetch checksum-pinned Node and Rust tools into `~/Library/Caches/local.prism.SafariUpdater/` on first use. The cache also holds npm and Cargo downloads. Removing this cache while the helper is closed causes a fresh download next time. No system-wide tool installation or shell changes are needed.
4. Build the native browser host and desktop app. Run the Safari panel tests, match the compiled UI assets to the executable, build the extension and sign the components with the helper’s local identity. Test the native bridge and browser scripts, and load the extension in WebKit on macOS 15.4 or newer. Verify the app, native host, extension, signing team, version and settings commands before installation.

Building runs release and dependency code under your user account. Only proceed if you trust the upstream project and this helper. A future change to the release workflow, source layout, signing key, dependencies or build tools may require an updated helper. It stops if verification, merging, compilation or testing fails. There is no fallback to stock Prism.

## Recovery and tests

**Show Log** reveals the latest build log at `~/Library/Logs/Prism Safari Updater/Build.log`. It can contain local paths. Review it before sharing. **Show Backup** reveals the previous app in `~/Library/Application Support/Prism Safari Updater/Backups/`. A failed post-install check triggers an automatic swap back. To restore manually, quit Prism and the helper, extract a known working ZIP, and replace `/Applications/Prism.app`. Backups contain only the app. A backup made during repair may lack Safari support.

Run the offline merge tests from a full checkout. They reproduce the Safari version, simulate a compatible later release and check that conflicts leave the source untouched.

```sh
/usr/bin/python3 -I -S extension/safari/updater/test_overlay.py -v
```
