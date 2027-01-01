# Safari on macOS

This opt-in build adds a Safari Web Extension to a **copy** of Prism.app. It uses the existing download manager and native messaging host. Safari loads the extension from inside Prism.app, so there is only one application to install.

## Build Prism with Safari in Settings

Use a Mac with Xcode, an Apple Development signing identity, a current stable Rust toolchain and Node.js 24 with npm. Run from the root of this branch in a local folder outside cloud sync. The script builds for the native Mac architecture, installs the locked npm dependencies and signs a new copy. Your installed Prism stays in place.

```sh
out="$(mktemp -d)/safari"
extension/safari/build-app.sh "$out"
extension/safari/test.sh "$out/Prism.app"
```

If you have several signing identities, set `APPLE_SIGNING_IDENTITY` to the identity you want before building. WebKit validation in the last command needs macOS 15.4 or later.

Open **Prism → Settings → Browser integration** after installation. Safari appears first in the browser list and the setup guide. **Safari Settings** opens the extension pane. The row reads the extension state from SafariServices separately from the last contact from any browser. **Ready** means Safari has enabled the extension and Prism has its native helper. Website permissions and automatic capture are separate choices. **Off** means the extension is disabled. **Unknown** means Safari did not confirm its state.

These previews show the settings components with sample browser states.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="screenshots/settings-dark.png">
  <img src="screenshots/settings-light.png" alt="Safari selected in the setup guide and listed first in Browsers with its Ready badge and Safari Settings button" width="740">
</picture>

## Add the extension to an existing release

For just the toolbar button, context menu and link capture, start with a trusted stock Prism.app. This quicker build re-signs a copy and leaves the compiled settings interface unchanged.

```sh
out="$(mktemp -d)/safari"
APPLE_SIGNING_IDENTITY="Apple Development" extension/safari/build.sh /Applications/Prism.app "$out"
extension/safari/test.sh "$out/Prism.app"
```

## Install and try it

1. Quit Prism. Keep a backup of the original application, then move the new Prism.app to `/Applications/Prism.app`. Launch Prism once. The extension sandbox may prevent the helper from running in a user Applications folder or a temporary build directory.
2. Open **Safari → Settings → Extensions**, check **Prism for Safari** and allow access on sites where you want to use it. Safari manages these permissions separately from Prism’s browser registration list.
3. In Prism, open **Settings → MCP & CLI** and turn on **Let AI agents and scripts use Prism**. The popup lists and controls downloads through the same command line. Without it, sending links still works and the popup says what is missing.
4. Right-click a download link and choose **Download with Prism**, or open the toolbar button to pick one of the page’s files or paste a direct file address.
5. To try automatic capture, enable **Capture file links** in the popup and reload a permitted page. Click a ZIP link and check that only Prism offers to download it. Hold Option to leave a click in Safari. Turn off capture to return to manual handoff.

To follow downloads only from Safari, turn off **Show the Download File dialog** and **Show the completion dialog** in **Settings → General**. Safari does not appear under **Settings → Browser integration → Browsers**, which lists browsers that use a registered native messaging host. The status above that list says **Extension connected** once the Safari extension has talked to Prism.

A stock application update replaces the entire bundle. To keep both the Safari row and the extension, build from an updated checkout containing the Safari changes using `build-app.sh`. To restore just the extension, run `build.sh` on the new stock app. To go back to stock, disable the extension, quit Prism and restore the original app.

This is a local development build. The release workflow, disk images and updater signatures are unchanged. Public distribution would require integrating the extension before signing and notarizing the app and creating update archives. See [Apple’s distribution guide](https://developer.apple.com/documentation/safariservices/distributing-your-safari-web-extension).

## Popup and toolbar icon

The popup shows the last 20 downloads with their progress, speed and time left. It can pause, resume, cancel and remove them, show a finished file in Finder or open it. Cancelled downloads go to Prism’s trash. **On this page** offers the archives and installers that the current page links to.

While something is downloading, the toolbar icon shows the joint progress. Its badge counts the downloads finished since the popup was last opened, or shows **!** if something failed. Safari unloads the background page after 30 seconds without events, so an alarm brings it back while there is something to follow.

Texts are in `web/_locales` and `native/*.lproj` (English and Spanish) and follow the language of the Mac.

## What gets captured

Automatic capture is off by default. On permitted sites, a top-frame content script handles unmodified clicks on common archive and installer links or same-origin links with a download attribute, in the same tab or a new one. It leaves private windows, scripted clicks, forms, named tabs and frames and blob URLs alone. This cannot intercept every download initiated by Safari.

The native handler checks Prism’s capture switch, excluded sites, key-only mode and extension list for filenames with a suffix. Prism checks its size threshold when it can determine the size. If Prism declines or the request expires, the content script attempts the original link in Safari if the page has not changed. For a link that asks for a new tab, the background page opens that tab. Sign-in protected files may require Safari.

## Native messaging and privacy

Safari sends native messages to the app extension. The sandboxed Swift handler validates the action, rebuilds an allowlisted message and pipes a single length-prefixed request to the bundled `prism-native-host`. For the popup it runs the helper’s `list`, `get`, `pause`, `resume` and `remove` commands with a validated download id, and only when Prism is already open. The helper handles Prism’s existing challenge and authentication. The handler uses Launch Services to open its containing Prism.app when necessary. There is no new listener, shell command, or URL scheme.

The extension requests outbound networking for the helper’s loopback connection and a read-only sandbox exception for the single connection file `~/Library/Application Support/Prism/ipc.json`. It passes the normal data directory explicitly because the app extension’s home is a sandbox container. Portable or custom data directories are unsupported. Read-only access to the Downloads folder lets the handler show or open a finished file, whose path always comes from Prism and never from the browser.

The browser extension stores the capture switch and, for the toolbar icon, the ids of running downloads, a count and the time of the last finished one. The popup receives names, sizes and progress, but not addresses or folders. It sends the file URL, including query parameters, and handoff metadata to Prism. The source page URL is checked locally for exclusions. No cookies, form data, arbitrary headers, browsing history or IPC credentials are forwarded to or from the web page. The popup and context menu work without cookie access.

## Tests and popup previews

`node --test extension/safari/tests/web.mjs` runs the browser tests independently, except those of the popup, which need a real page. On macOS, `extension/safari/test.sh` also runs all of them in WebKit and tests the Swift bridge with mock replies. Pass a built Prism.app to additionally verify its signature and load the extension with WebKit (macOS 15.4+ with a compatible SDK).

The screenshots show the same popup with sample downloads in WebKit.

<img src="screenshots/safari-light.png" alt="Light popup with a list of downloads" width="338">
<img src="screenshots/safari-dark.png" alt="Dark popup with a list of downloads" width="338">
