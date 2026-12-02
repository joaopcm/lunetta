# Lunetta

Open source screenshot and screen recording app for macOS.

## Features

- Capture an area (`⇧⌘2`), a window (`⌃⇧⌘2`) or the full screen (`⇧⌘1`) to a PNG in your save folder, with the macOS shutter sound (off in Settings)
- Capture Text (`⌥⇧⌘2`): drag over any text on screen and it goes to the clipboard as plain text. Recognition runs on-device, and nothing is saved to disk. Plays the same shutter sound
- Smart Snap (`⌃⌥⇧⌘2`): drag around something, like a button, and Lunetta outlines the part that stands out from the background. − and + change how much contrast counts (Lunetta remembers where you left it), drawing again picks inside the new area, and a click, Return or Space captures just the outlined part. The screen stays frozen while you pick
- Record an area (`⌥⇧⌘5`) or a window (`⌃⌥⇧⌘5`) to an MP4 (H.264 or HEVC, at 60 or 30 fps, in Settings). A 3 s countdown comes first (Esc cancels it, a click on it starts right away), and everything outside a recorded area dims. While recording, floating controls pause, resume, stop and discard, and the menu bar shows the recorded time; click it or press the shortcut again to stop. None of it shows up in the recording. Countdown and sounds can be turned off in Settings. The picked area or window stays up before recording, with a toolbar under it to set system audio, microphone and which input, camera, pressed keys and click highlights. An area can still be resized by its grips and moved by dragging inside (or nudged with the arrow keys). A window recording follows the window around, but with the camera or pressed keys on it records the window where it stood when recording started, so they show up in it. Return or Record starts the countdown, Esc drops it. Choices start off and are remembered for the next recording. If a choice needs a permission Lunetta doesn't have (Microphone, or Input Monitoring for pressed keys), the toolbar says which and won't record until it's fixed
- Recordings render in the background after you stop. The thumbnail shows up right away with the progress on it, and copy, save and upload wait for the finished MP4. Dragging it out starts once it's done. Closing the card doesn't stop the render, and if it fails the card says so and has a Try Again button. Anything bigger than 4K is scaled down to fit 3840 × 2160; turn "Limit recordings to 4K" off in Settings to keep the screen's own size
- Quick-access thumbnail after each capture: copy, upload, save as, annotate, pin or drag it out. Captures pile up in the corner; drag the pile to drop every file in it at once, in the order you took them
- Upload to your own S3-compatible bucket (AWS S3, Cloudflare R2, MinIO, ...): one click puts the capture there and its public link on the clipboard. Turn on Upload after capture in Settings to skip the click. Your bucket is the only place Lunetta ever sends anything
- Screenshots save as PNG by default. Pick JPEG or WebP under File format in Settings > Capture for smaller files. JPEG fills transparency with white; WebP is lossless and holds up to 16383 pixels a side
- Compress after capture (off by default, in Settings): each capture shrinks on this Mac before it's copied or uploaded, and its thumbnail says by how much. The compression level (Low, Medium or High, in Settings > Capture) decides how hard: Low never changes a pixel, Medium keeps screenshots to 256 colors and encodes recordings again in their own format, and High keeps 64 colors and fits recordings in 1920 × 1080. JPEG and WebP screenshots are already compressed and stay as saved, and so does a capture that wouldn't get smaller
- Compress copied images and recordings (off by default, in Settings): a PNG, TIFF or BMP image or a recording you copy in any app gets a thumbnail that compresses a copy of it, and the smaller copy replaces it on the clipboard. The file you copied stays as it is
- Every shortcut can be changed in Settings

## Performance

Measured 2026-11-27 on an M4 Pro, macOS 27.2.1, against CleanShot X 5.0.4: idle memory 18 MB vs 57 MB, idle CPU 0.001% vs 0.003%, area overlay 29.1 ms median from hotkey vs 88.1 ms, app size 7 MB vs 71 MB. Both apps got the same synthetic hotkey with freeze screen off, and latency is to the window server ordering in each app's full-display capture window, not to photons on screen. Details in [docs/perf/2026-11-27.md](docs/perf/2026-11-27.md).

## Status

Early development. Not usable yet.

The work left lives in [GitHub issues](https://github.com/joaopcm/glint/issues), grouped by milestone and sorted by the `priority: p1` to `p3` labels. Each issue has its requirements and acceptance criteria, so it can be picked up on its own.

## Build

Runs on macOS 15+. Building needs Xcode 26+ (the macOS 26 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open Lunetta.xcodeproj
```

## Test

On macOS, run all three suites:

```sh
xcodegen generate && xcodebuild -scheme Lunetta -destination 'platform=macOS' test
(cd Packages/LunettaCore && swift test)
(cd Packages/LunettaCapture && swift test)
```

UI tests drive the real app: they press the hotkeys, drag and click, so they take over the keyboard and pointer while they run. The first local run needs Screen Recording granted to the Debug build, and Accessibility granted to `LunettaUITests-Runner` so it can press the hotkeys.

```sh
xcodegen generate && xcodebuild -scheme LunettaUI -destination 'platform=macOS' test
```

A local UI test run quits your installed Lunetta and doesn't relaunch it, and the Copy test overwrites your clipboard.

`LunettaCore` also builds and tests on Linux. The app and `LunettaCapture` need macOS.

## Install a dev build

Every CI run uploads a signed `Lunetta-<short-sha>` artifact. All builds share one signing certificate, so the Screen Recording permission survives updates.

You unzip twice: GitHub wraps every artifact in its own zip, and inside it is `Lunetta.zip`, which `ditto` made so the signed bundle keeps its signature and extended attributes.

1. Download the artifact from the latest green run of the `ci` workflow and unzip it.
2. Unzip `Lunetta.zip` and move `Lunetta.app` to `/Applications`.
3. Clear the quarantine flag:

```sh
xattr -d com.apple.quarantine /Applications/Lunetta.app
```

## Install a local build

```sh
scripts/install-local.sh
```

Builds Release from your checkout, installs it to `~/Applications/Lunetta.app`, and relaunches Lunetta if it was running. It signs with a code-signing identity named `Glint Local Dev` (override with `LUNETTA_SIGN_IDENTITY`), so Screen Recording and Microphone permissions survive rebuilds. `LUNETTA_SIGN_IDENTITY=-` signs ad-hoc instead, and the permissions reset on every install.

Create the identity once. It's self-signed, trusted only for code signing on your Mac, and the keys never touch the repo:

```sh
d="$(mktemp -d)"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=Glint Local Dev" \
  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
  -keyout "$d/key.pem" -out "$d/cert.pem"
/usr/bin/openssl pkcs12 -export -inkey "$d/key.pem" -in "$d/cert.pem" -name "Glint Local Dev" \
  -passout pass:lunetta -out "$d/id.p12"
security import "$d/id.p12" -k ~/Library/Keychains/login.keychain-db -P lunetta -T /usr/bin/codesign
security add-trusted-cert -r trustRoot -p codeSign -k ~/Library/Keychains/login.keychain-db "$d/cert.pem"
rm -rf "$d"
```

`security find-identity -v -p codesigning` should now list `"Glint Local Dev"`.

## Benchmark against CleanShot X

```sh
scripts/bench.sh
```

Installs a local build of the latest `origin/main` (same signing as above; `--ref <git ref>` builds another branch or commit), then measures it against the CleanShot X on your Mac, Setapp or direct: idle memory, CPU and wakeups, time from trigger to the area overlay on screen, and app size. It writes `docs/perf/<date>.md` and rewrites the Performance line above; commit both. It takes about 15 minutes, and Lunetta and CleanShot X are relaunched afterwards if they were running.

You can keep using the Mac while it runs. Each app is quit and relaunched a few times, and the report counts your keyboard and mouse input during the idle minutes, since a busy desktop adds noise to them. For the latency presses it waits until you've stopped typing and moving the mouse for 3 s, prints `waiting for 3 s without input to press ⇧⌘2…` while it does, then flashes each app's full-screen capture overlay for a fraction of a second, 10 times per app. A press your input lands in is thrown away and done again. The app running the shell needs Accessibility to post the hotkeys and Input Monitoring to tell your input from them; the script checks both before it starts.

## Release

Pushing a `v*` tag runs the `release` workflow: it builds Release, signs with Developer ID, notarizes and staples the app and a DMG, checks them with `spctl -a -vv` and `stapler validate`, and publishes `Lunetta-<version>.dmg` to GitHub Releases with the notes in `.github/release-notes.md`. Running it by hand from the Actions tab does the same but uploads the DMG as an artifact instead of publishing. The tag has to match `CFBundleShortVersionString` in `App/Info.plist`, so bump that first.

Check the build and the DMG without any secrets:

```sh
scripts/release.sh --dry-run dist
```

It signs ad-hoc and skips notarization, but checks everything else: nested code signed inside out, hardened runtime on, `get-task-allow` gone (notarization rejects it, and Xcode's ad-hoc Release builds carry it), and the app inside the DMG still verifies. PRs that touch the release files run it in the `release-dry-run` workflow.

The workflow stops before building if any of these repo secrets is missing, and names each one. They all need a paid Apple Developer Program membership:

| Secret | How to get it |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | In Xcode > Settings > Accounts > Manage Certificates, add a "Developer ID Application" certificate. In Keychain Access, export it with its private key as a `.p12`, then `base64 -i cert.p12 \| gh secret set DEVELOPER_ID_P12_BASE64` |
| `DEVELOPER_ID_P12_PASSWORD` | The password you set on that export: `gh secret set DEVELOPER_ID_P12_PASSWORD` |
| `NOTARY_API_KEY_P8_BASE64` | In App Store Connect > Users and Access > Integrations > App Store Connect API, create a team key with the Developer role and download `AuthKey_<id>.p8` (only downloadable once), then `base64 -i AuthKey_<id>.p8 \| gh secret set NOTARY_API_KEY_P8_BASE64` |
| `NOTARY_API_KEY_ID` | The Key ID next to that key |
| `NOTARY_API_ISSUER_ID` | The Issuer ID above the keys list |

Moving from the dev certificate to Developer ID changes Lunetta's designated requirement, so everyone grants Screen Recording (and Microphone) once more after installing the first release. The release notes say so.

## License

MIT
