# Developing OpenBean

## Build and run

```bash
Scripts/fetch-deps.sh          # sherpa-onnx library + SenseVoice and VAD models (once)
Scripts/make-signing-cert.sh   # optional but recommended, see below
bin/build-app                  # XcodeGen + xcodebuild → ".build/OpenBean Dev.app"
open ".build/OpenBean Dev.app"
```

What you build is **OpenBean Dev**, a separate app from the released OpenBean: its own bundle identifier
(`dev.openbean.app.dev`), its own data in `~/Library/Application Support/openbean-dev`, its own permissions, a small
“D” next to the menu bar icon, and no automatic updates. Both can be installed on one Mac. It answers
`openbean-dev://` links and `openbean://` too. Don't run both at once: each would connect to the recorder and react
to its button. `OPENBEAN_FLAVOR=release bin/build-app` builds with the release identity instead.

A setup assistant walks you through connecting the recorder, downloading the speech models (~240 MB) and the
permissions. macOS asks for **Bluetooth**; to type into other apps OpenBean also needs
**System Settings → Privacy & Security → Accessibility** (shown as *Device Control and Data Access* on some versions).

To work on the app in Xcode: `cd App && xcodegen generate && open OpenBean.xcodeproj`.

**Demo build and UI screenshots.** `OPENBEAN_FLAVOR=demo bin/build-app` builds **OpenBean Demo**
(`dev.openbean.app.demo`, data in `~/Library/Application Support/openbean-demo`, only `openbean-demo://` links) with
the `DEMO` compile condition: a fixed set of made-up recordings, transcripts and summaries, and a fake recorder.
It never starts Bluetooth, loads speech models, calls an LLM or touches the keychain, so it can run next to your
everyday copy. Switch its state with links such as `openbean-demo://demo/state/syncing` or
`openbean-demo://demo/hud/listening` (the full list is at the top of `App/OpenBean/Demo.swift`).
To see the notes for each conversation, start it with a folder that already exists, for example
`open ".build/OpenBean Demo.app" --args -demoVault /tmp/demo-vault`. With a `.obsidian` folder inside, it counts as an
Obsidian vault, otherwise as a folder of Markdown files. The demo then writes notes for all its recordings there.
`bin/ui-shots [folder]` builds it, steps through every page and state in light and dark, saves window screenshots
(default `.build/ui-shots`) and writes a contact sheet, `index.html`. It needs Screen Recording permission for the
terminal it runs in, and brings the demo windows to the front for a minute or two.
The same made-up data feeds the SwiftUI previews in `App/OpenBean/Previews.swift` (Debug builds only): open the
project in Xcode, open that file and pick a preview in the canvas. Previews keep their data in
`Application Support/openbean-preview` and never start Bluetooth, the shortcut or the updater.

**Why the signing certificate:** macOS remembers permissions per code signature. With ad-hoc signing every rebuild
looks like a new app and you have to grant Accessibility again. `make-signing-cert.sh` creates a self-signed
"openbean local signing" certificate in your login keychain; `bin/build-app` uses it automatically, so permissions
survive rebuilds. It is for local development only.

## Releases

This fork publishes only to its own repository, `Alioun/openbean`, from its `master` branch. That release target is
set once, as `REPO` and `BRANCH` in `Scripts/appcast.py`. The DMG download URL, the release page and the feed URL
that the app reads (`SUFeedURL`) all derive from it. `bin/publish` stops before it reads anything remote when
`origin` is another repository or the current branch is not `master`, also with `--dry-run`.

The fork has published no release yet, so `appcast.xml` has no items. Upstream released 0.2.0 to 0.5.0, builds 1
to 6, from `imraywang/openbean` under its own Sparkle key. Their notes stay in `docs/release-notes/` as history.
Neither script will release those versions or build numbers again.

Releases are built with `bin/release`: Developer ID signing with the hardened runtime, including Sparkle's nested
helpers, a DMG, notarization and stapling, then an EdDSA signature for Sparkle and a new item in `appcast.xml`.
`bin/release --no-notarize` skips notarization and writes the appcast only to `.build/release/`. Before it builds
anything, `bin/release` checks offline that the signing identity is given, that `SUFeedURL` is the fork's feed,
that `SUPublicEDKey` is set and is not upstream's, and that the version and build are new. After the build it
checks that the app's `Info.plist` carries that feed, that key, that version and that build.

### Before the first release

Local builds need none of this. A build without `SUPublicEDKey` runs normally and has no updater: Settings disables
*Check now* and the automatic-check toggle. Until the fork has its own key, the app trusts no update package.

1. **Developer ID.** Install a *Developer ID Application* certificate in the login keychain and give it to the
   scripts. Nothing defaults to upstream's team:

   ```bash
   export OPENBEAN_TEAM_ID="<team ID>"
   export OPENBEAN_RELEASE_ID="Developer ID Application: <name> (<team ID>)"
   ```

2. **Notarization.** Store the credentials once. The command asks for an app-specific password:

   ```bash
   xcrun notarytool store-credentials openbean-notary --apple-id "<Apple ID>" --team-id "$OPENBEAN_TEAM_ID"
   ```

   `OPENBEAN_NOTARY_PROFILE` picks another profile name.
3. **Sparkle key.** Build once with `bin/build-app` to fetch Sparkle's tools, then create the fork's key pair. The
   private key goes into the login keychain, and the tool prints the public key:

   ```bash
   App/build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys
   ```

   Add the public key to `App/project.yml` under the OpenBean target's `info.properties` as
   `SUPublicEDKey: <public key>`. Keep an encrypted backup of the private key outside the repository.
4. **Version.** Pick a version upstream never released, such as 0.6.0, and a build number of 7 or higher.

Copies built before the fork had its key, and copies of upstream's app, don't trust the fork's key. Their users
install the first fork release by hand from the GitHub release. Sparkle updates them after that.

`SUEnableAutomaticChecks` stays `false`, so the app checks only when the user asks. Turn it on in
`App/project.yml` once the fork publishes releases regularly.

### Ship a version

1. In `App/project.yml` set `MARKETING_VERSION` and add 1 to `CURRENT_PROJECT_VERSION`. Sparkle compares the build
   number, and the scripts refuse a build or version already in `appcast.xml` or released upstream.
2. Write the release notes in Markdown: `docs/release-notes/<version>.en.md`, plus `<version>.zh-Hans.md` for
   Simplified Chinese if you like. They are embedded in `appcast.xml` (`<description sparkle:format="markdown"
   xml:lang="…">`, Sparkle 2.9+) and shown in the update window in the user's language, English otherwise. Without
   them the update window shows no notes.
3. Run `(cd App && xcodegen generate)`. Commit the project changes, generated plist and release notes,
   then push them to the fork's `master`. Run `bin/release` on that commit. It updates `appcast.xml` at the repo root.
4. Run `bin/publish --dry-run` to see the checks and the steps, then `bin/publish`. It checks the release target,
   the project's feed and key, and the app inside the DMG. It then creates the GitHub release `v<version>` in
   `Alioun/openbean` at the current commit, which must already be on `origin/master`, with the DMG and its
   `.sha256`. It waits until the public download URL answers, downloads the DMG and checks its SHA-256, size,
   notarization ticket and Sparkle signature. Only then does it commit `appcast.xml` and push `master` to `origin`.
   It stops at the first failure. Installed copies read the feed from `master`, so the feed must never go out
   before the DMG. The commit uses `OPENBEAN_COMMIT_EMAIL`, or else the GitHub noreply address of the `gh` account.

`Scripts/test-release.zsh` runs the offline tests: the generated links and feed, and the checks that make both
scripts refuse a wrong target or an incomplete configuration. It needs no network, keychain or build.

## Command-line tool (macOS 14+)

```bash
bin/openbean scan          # find your recorder
bin/openbean list          # device info + recordings
bin/openbean bind          # firmware 03.5x / 03.6x: bind an unbound recorder and save the binding key
bin/openbean pull latest   # download, decrypt and save the newest recording as .ogg
bin/openbean live 15       # record 15 s and stream it live
bin/openbean watch 60      # print events the device sends, e.g. when you press its button
bin/openbean delete <id> --yes   # delete one recording from the recorder (see below)
```

`delete` refuses unless the recording's audio is on this Mac (`Library/<id>/audio.ogg` of the app, `--dev` for the
OpenBean Dev build's library, or `--local <file.ogg>`)
and decodes to the length the recorder lists, and it re-reads the list afterwards to confirm. Without `--yes` it only
checks the local copy and sends nothing.

`bin/openbean` wraps the CLI in a tiny `.app`: macOS only grants Bluetooth access to apps.
`bin/openbean wifi <id>` uses the much faster Wi‑Fi path; it temporarily joins the recorder's own access point,
so **your Mac is offline for about a minute**, then reconnects to your usual network.

The CLI and the voice app both connect to the recorder; quit one before using the other.

## Use it as a library

`OpenBeanKit` (macOS 14+, iOS 17+) is the device layer; `OpenBeanVoice` (macOS 26+) is the speech pipeline.

```swift
let link = Link()
try await link.waitPoweredOn()
let device = await link.scan(seconds: 6).first { $0.serviceMatch }!
try await link.connect(device.peripheral)

let session = D3200Session(link: link)
print(try await session.deviceInfo()!)
try await session.handshake()
for file in try await session.listFiles() { print(file.id, file.durationSeconds) }

// React to the recorder's button and stream live audio
session.observeEvents { event in
    if case let .recordingStarted(fileId) = event {
        _ = try? session.startRealtime(fileId: fileId) { seq, opusFrame in /* 20 ms of Opus */ }
    }
}
```

The wire protocol is documented in [docs/PROTOCOL.md](PROTOCOL.md) so it can be ported to other languages and platforms.
