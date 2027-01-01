# Prism Safari Updater

This optional Mac app adds a locally built Safari extension to the latest stock Prism release. Open it when you want to check for an update. It has no background service.

**Choose which Prism build you want.** The updater keeps the Safari toolbar button, context menu and optional link capture. It replaces the desktop app with the stock build, so the custom Safari controls in Prism settings disappear. To keep those controls and other desktop changes, use [the full source build](../build-app.sh) instead.

## Build locally

Use an Apple silicon Mac running macOS 14 or newer with Xcode 16 or later, the command line tools and a valid Apple Development signing identity. Keep a trusted, unmodified Apple silicon copy of Prism.app available as input. The script works on a separate copy. It rejects an app with the Safari extension already embedded.

Run from the repository root, replacing the input path with your stock copy.

```sh
extension/safari/updater/build.sh "/path/to/stock/Prism.app"
```

An optional second argument names a new output directory. If you have multiple development certificates, set `APPLE_SIGNING_IDENTITY` to the name or fingerprint of the one used for the Safari extension. The default is `Apple Development`. Ad hoc signing is unsupported.

The script uses [the Safari build script](../build.sh), compresses the resulting extension and signs the updater with your development identity. It prints the path to **Prism Safari Updater.app**. Move that app to Applications for future use. Keep the signed binary local. It contains your development signature. Rebuild it when the extension changes or you renew your signing certificate.

## Update or repair

1. Keep Prism in `/Applications/Prism.app`. Finish active downloads and open **Prism Safari Updater**. It needs a network connection and access to your development identity in Keychain.
2. Choose **Update** to install a newer release. Prism’s own **Restart & update** replaces the entire bundle and removes the extension. If that happened and Prism already matches the latest release, choose **Restore Safari** in the helper. It never downgrades Prism.
3. The helper prepares and verifies the replacement, saves the previous app in a ZIP, asks Prism to quit, swaps the two copies and opens Prism. macOS may request App Management permission.
4. Check **Safari → Settings → Extensions → Prism for Safari**. Allow access to a test site and right-click a direct ZIP link. Choose **Download with Prism** and cancel the dialog. For automatic handoff, enable **Capture file links** in the toolbar popup and reload the page. See [Safari limitations](../README.md#what-gets-captured).

## Verification and recovery

The updater reads [Prism’s release feed](https://github.com/FortoGraphy/prism-download-manager/releases/latest/download/latest.json). Before unpacking the Apple silicon archive it verifies the publisher signature and signed version using the public key from [Prism’s updater configuration](../../../app/src-tauri/tauri.conf.json). No release is bundled. Changes to that key, the release format, entitlements or native messaging protocol may require a new build.

The helper checks its own signature on disk to verify the embedded extension ZIP and entitlements. It uses the certificate that signed the running helper to sign the updated browser host, extension and app. It checks the signing team against the existing extension, when present. If the final installation check fails, it attempts to swap back the old app.

**Show Backup** reveals the previous app archive in `~/Library/Application Support/Prism Safari Updater/Backups/`. To restore manually, quit Prism and the updater, extract a known working backup and replace `/Applications/Prism.app`. Backups contain the app only. An archive made before a repair may contain stock Prism without the extension.
