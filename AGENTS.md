# AGENTS.md

Guidance for AI agents and contributors working in this repository.
Human-friendly overview lives in `README.md`; this file is the operational
cheat sheet for making and verifying changes.

## What this is

OkWhispr is a tiny, local-first dictation app for macOS (Apple Silicon,
macOS 15+). Hold the **right Command** key, speak, release; the transcript is
typed into the active text field. Transcription runs on-device with the Cohere
Transcribe 2B model via MLX. It is a menu bar app (no dock icon).

## Language and conventions

- Source, comments, variables, and commit messages are in English.
- No emojis, no em-dashes in code, comments, or docs.
- The Swift target uses Swift 5 language mode (see `Package.swift`) on purpose,
  to avoid heavy strict-concurrency churn in AppKit / Carbon / AVAudio code.
  Do not flip it to Swift 6 mode casually.
- Do not add telemetry, cloud calls, or API keys. The design contract is
  local-first: nothing about audio or transcripts leaves the machine.

## Build

```bash
./build.sh            # release build, installs to ~/Applications/OkWhispr.app
./build.sh --debug    # faster debug build, installs
./build.sh --dmg      # build, install, and create a distributable DMG
./build.sh --open     # install, then quit the running copy and open the new one
```

Notes:

- Build products live in `~/Library/Developer/OkWhispr/build`, outside the
  repo (scratch path is fixed in `build.sh`).
- The first build fetches MLX and the Swift toolchain dependencies and can take
  several minutes.
- The Metal Toolchain Xcode component must be installed:
  `xcodebuild -downloadComponent MetalToolchain`.
- If a build then fails on a stale `metal` compiler path (a missing
  `.../MetalToolchain-*/Metal.xctoolchain/usr/bin/metal`), the SwiftPM / Xcode
  cache points at an old cryptex mount. Clear it without refetching MLX, then
  rebuild:

  ```bash
  SCRATCH=~/Library/Developer/OkWhispr/build
  rm -rf "$SCRATCH/out/Intermediates.noindex/XCBuildData" \
         "$SCRATCH/out/Intermediates.noindex/mlx-swift.build" \
         "$SCRATCH/.buildSystem_release" "$SCRATCH/.buildSystem_debug"
  ```
- `build.sh` bundles `mlx.metallib` into the `.app` so MLX can load its GPU
  kernels at runtime. If the metallib is not found, the
  build stops, because the app could not run the model. The app is signed in a
  staging folder and only then replaces the installed one.
- `build.sh` signs the app with a Developer ID certificate (from
  `.env.signing`) when one is available, otherwise an Apple Development
  identity, otherwise ad hoc. A real signature uses the hardened runtime plus
  `OkWhispr.entitlements`. See the signing section below. Signature and
  install path are tied to TCC permissions, so keep both stable.

## Test

Unit tests cover the pure logic in `OkWhisprCore` (hotkey state machine,
dictation flow, capture gate). Add logic there, not in the app target, when it
can be tested without UI or hardware:

```bash
swift test --scratch-path ~/Library/Developer/OkWhispr/build
```

The transcription pipeline is validated with the hidden CLI mode:

```bash
# German and English test clips from the system voices
say -v Anna -o /tmp/test_de.aiff "Guten Morgen, das ist ein Test."
say -v Samantha -o /tmp/test_en.aiff "Good morning, this is a test."

BIN=~/Library/Developer/OkWhispr/build/debug/OkWhispr
"$BIN" --transcribe /tmp/test_de.aiff --language de --variant int5
"$BIN" --transcribe /tmp/test_en.aiff --language en
```

Measure the recorder with the current default microphone (nothing is saved). Run
it with AirPods after every change in `Recording/`:

```bash
"$BIN" --record-selftest --count 5 --seconds 2 --gap 0
```

Verify the global hotkey without a real keypress (do not type meanwhile, another
key cancels the simulated hold):

```bash
~/Applications/OkWhispr.app/Contents/MacOS/OkWhispr --hotkey-selftest
```

It prints `PASSED` / `FAILED` with the permission state. A `FAILED` with
`inputMonitoring=false` means Input Monitoring is not granted yet.

Logs: `~/Library/Logs/OkWhispr.log`.

After changing UI or layout, confirm visually: build, install, relaunch
(`./build.sh --open`), and check the menu bar panel and the Settings window in
both light and dark mode.

## Signing and notarization

`build.sh` resolves a signing identity in priority order and signs the app
bundle in `~/Applications/OkWhispr.app`:

1. `DEVELOPER_ID_APPLICATION` from `.env.signing` (Developer ID, the default).
2. `SIGN_IDENTITY` environment override.
3. The auto-detected `Apple Development:` identity.
4. Ad hoc (`-`) when no certificate is present.

A real signature (anything but ad hoc) is signed with `--options runtime`
(hardened runtime) plus `OkWhispr.entitlements`:

- `com.apple.security.app-sandbox = false` - the app types into the frontmost
  app via a CGEventTap and pastes with Cmd-V, which needs Accessibility and is
  incompatible with the sandbox.
- `com.apple.security.device.audio-input = true` - microphone
  access under the hardened runtime.

There is intentionally no `network.client` or `keychain-access-groups`: the app
is local-first and keeps that contract.

Credentials live in `.env.signing` (gitignored via `.env*`), following the
pattern from `freelancetimewise/macos-app`:

```bash
export DEVELOPER_ID_APPLICATION="Developer ID Application: Name (TEAMID)"
export APPLE_ID="apple-id@example.com"
export APPLE_TEAM_ID="TEAMID"
export APPLE_APP_PASSWORD="xxxx-xxxx-xxxx-xxxx"
```

Notarization is optional and only runs when `NOTARIZE=1`:

```bash
NOTARIZE=1 ./build.sh
```

It requires a Developer ID certificate plus `APPLE_ID`, `APPLE_TEAM_ID`, and
`APPLE_APP_PASSWORD` from `.env.signing`, then zips the app, submits it with
`xcrun notarytool ... --wait`, and staples the ticket with `xcrun stapler`.

A distributable DMG is created with `--dmg`. It ships the just-built, signed app
plus an `Applications` symlink for drag-to-install, and lands at
`~/Library/Developer/OkWhispr/build/dist/OkWhispr-<build>.dmg`. Combine it with
`NOTARIZE=1 ./build.sh --dmg` to sign, notarize, and staple the image itself
(the installed `.app` is still notarized separately on the normal path).

TCC caveat: Microphone and Accessibility are tied to the signature. Switching
the identity (for example Apple Development to Developer ID) or the install path
changes the signature and resets TCC, so you must re-grant Microphone and
Accessibility once after the first signed build.

A stale TCC entry (still shown as on in System Settings but tied to a previous
signature) makes `CGPreflightListenEventAccess()` return false, so the hotkey
silently does not fire. The app self-heals this with a "Reset permissions..."
action (menu bar and Settings > Permissions): it runs `tccutil reset` for its
own Input Monitoring, Accessibility, and Microphone entries, then re-requests
them. One reset is enough as long as the signing identity and install path stay
the same; a new identity or path re-breaks TCC and needs one more reset.

Verify a signed build locally:

```bash
codesign --verify --deep --strict ~/Applications/OkWhispr.app
codesign -dv --verbose=4 ~/Applications/OkWhispr.app  # shows the runtime
```

## Architecture

Pipeline:

```
hold right Cmd  ->  AVCaptureSession records the mic (16 kHz mono Float32)
release Cmd     ->  Cohere Transcribe 2B (MLX) transcribes locally
                  ->  text goes on the pasteboard and is pasted with Cmd-V
                      (the previous clipboard content is restored afterwards)
```

`Sources/OkWhisprCore/` holds the pure logic. `DictationFlow` decides what happens
from key press to transcript, and `AppState` only carries out its effects.

The app source tree (`Sources/OkWhispr/`):

- `App/`        menu bar scene, app delegate, hotkey wiring, `AppState`.
- `Hotkey/`     `CGEventTap` on flags-changed; hold right Cmd. Needs Input Monitoring.
- `Recording/`  `AVCaptureSession` mic capture. Do not go
  back to `AVAudioEngine`: with AirPods it stops itself on the profile switch and
  needs seconds to restart. All session work stays off the main thread, because
  the event tap callback must return quickly.
- `Transcription/`  `Transcriber` protocol, `CohereTranscriber` (MLX), an Apple
  on-device engine (`SpeechAnalyzer`, macOS 26+), and the registry.
- `Input/`      pasteboard plus synthetic Cmd-V injection.
- `UI/`         menu bar panel and Settings window.
- `CLI/`        hidden `--transcribe <file>` test mode.
- `Permissions/`  microphone, accessibility, and login-item handling.
- `Util/`       settings (`UserDefaults`), logger, enums.

Rules that are easy to break:

- The model is loaded from disk without any request. The library asks Hugging Face
  on every load with `offlineMode: false`, so only use that for a missing or
  incomplete model. Test with `HF_ENDPOINT=http://127.0.0.1:9`: the start must not
  become slower.
- Test a first download with `QWEN3_CACHE_DIR` pointing to a temporary folder
  (about 1.7 GB), not by deleting the real model.
- Command line modes start in `EntryPoint` without the SwiftUI app. Do not create
  `AppState` there.
- Do not implement `applicationShouldTerminate` to stay resident. It blocks logout
  and restart.
- Do not add timers that touch the menu bar icon. Every assignment redraws it on
  all displays.
- Do not insert text through the Accessibility API. Electron apps and some browsers
  do not expose their text fields; it never worked in practice.
- Never log transcripts or which keys were pressed.
- `speech-swift` is pinned to a revision in `Package.swift`. After changing it, run
  all self-tests, also with `HF_ENDPOINT=http://127.0.0.1:9`.
- Write transcripts to the pasteboard only through `TextInjector`, which restores
  the previous content and keeps the text on this Mac.

Engine pluggability: transcription is behind the `Transcriber` protocol, so a new
on-device engine can be added without touching the recording or UI layers. Add a
new engine and register it in `TranscriberRegistry`.

## Current status and known limitations

- Default and recommended engine: Cohere Transcribe 2B (MLX), verified
  end-to-end for German and English.
- Apple on-device engine: `SpeechAnalyzer` / `SpeechTranscriber` (macOS 26+),
  using the system speech model. Unavailable on macOS 15. Cohere stays the
  default. CLI: `--engine apple`.
- The hotkey requires Input Monitoring permission. Pasting requires Accessibility
  permission; without it the transcript is only copied to the clipboard.
- Launch-at-login persistence is not guaranteed with an ad-hoc signature,
  because each rebuild changes the signature and can reset TCC permissions. For a
  stable experience sign with a stable identity (a Developer ID from
  `.env.signing`, or an Apple Development identity) and install to the same path
  every time.

## Do and do not

- Do: build and run the CLI self-tests after changing the transcription,
  recording, or hotkey paths.
- Do: keep the app menu-bar-only and local-first.
- Do not: delete or move files, folders, or the install path without explicit
  user permission.
- Do not: add cloud dependencies, telemetry, or network calls for the core
  transcription path.
- When proposing code changes, present a short plan first and wait for
  confirmation before editing.
