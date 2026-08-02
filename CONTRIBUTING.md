# Contributing to pseye-osx-arm64

Thanks for wanting to help! This repo brings the PlayStation Eye (USB
`1415:2000`) back to life on Apple Silicon. Here's how to pitch in.

## What this project is (and isn't)

- **It is**: a working userspace capture library (`src/ps3eye.cpp`, libusb)
  and a menu-bar app (`PSEyeCam`) that streams the camera as MJPEG over HTTP
  on localhost — works in browsers, VLC, OBS, and any network-stream-capable
  app. The 4-channel mic works out of the box via Apple's USB audio driver.
- **It is NOT**: a system extension or camera driver that other apps recognize
  as a webcam through AVFoundation/QuickTime/FaceTime. That path requires a
  **paid Apple Developer ID team**, which this project's free-account author
  cannot use.

## The big ask: system-extension port

If you have a **paid Apple Developer ID** ($99/yr) and want the PS3 Eye to
appear natively in QuickTime, FaceTime, and every AVFoundation app:

**Porting this to a working CMIOExtension system extension would be highly
appreciated.** The groundwork is already here:

- `extension/Sources/` — a CMIOExtension provider (Swift, modeled on OBS's
  camera-extension) with `DeviceSource`/`StreamSource`/`ProviderSource`
- `app/` — the container app that submits `OSSystemExtensionRequest`
- `project.yml` — xcodegen project; `xcodegen generate` then xcodebuild with
  `DEVELOPMENT_TEAM` + `-allowProvisioningUpdates` should build it
- The capture library is verified working; the extension just needs real
  signing + the standard system-extension approval flow

The code paths exist but were never exercised with a valid Developer ID
signature. A PR that makes the system extension install and register on a
paid account would be a landmark for this abandoned piece of hardware.

## Getting started

```sh
./server/build.sh                          # build the PSEyeCam app
cp -R build/cam/PSEyeCam.app ~/Applications/
open ~/Applications/PSEyeCam.app           # menu-bar icon; stream on :8765
./build/pseye list                         # CLI: enumerate
./build/pseye bench --seconds 5            # CLI: measure fps
```

Build dependencies: Homebrew `libusb`, `cmake`, `xcodegen`; Xcode command
line tools. No signing identity needed for the app (ad-hoc).

## Code layout

```
src/ps3eye.{h,cpp}        capture library (OV534+OV7720 protocol, libusb)
src/main.cpp              CLI: list / snap / bench
extension/pseye_capi.{h,cpp}  C shim so Swift can drive the C++ library
server/PSEyeServer.swift  capture thread + HTTP MJPEG server (Swift)
server/PageHTML.swift     root-page HTML/CSS/JS (served verbatim at /)
server/main.swift         menu-bar app (NSStatusItem)
tests/                    stub-camera server suite + app smoke test (no hardware)
extension/Sources/        CMIOExtension provider (future paid-account path)
app/                      system-extension container app (same)
dal/                      classic DAL plugin (abandoned; macOS 12.3+ deprecated)
tools/                    mic checks, CMIO probes, sandbox probe
reference/                upstream sources fetched for study (with licenses)
chat/                     process narrative + redacted session log
```

## Testing

- **No-hardware suite (runs in CI on every push/PR)**: `make test` runs
  `./tests/run_tests.sh` (server against the stub camera) and
  `./tests/smoke_app.sh` (app bundle build + codesign + plist). Neither
  needs a PS3 Eye — keep it green.
- **Camera is exclusive**: `pkill -f PSEyeCam` before running CLI/harness
  tests, or they fail with a plain start error (device contention, not a
  crash).
- **Flaky races need repeated runs**: run stop/start cycles 5–10× and watch
  both stderr AND exit code (`for i in $(seq 1 6); do bin >out 2>err; echo $?; done`,
  grep err for `Assertion`/`Segmentation`).
- **Wire format**: verify with a strict HTTP client (Python `http.client`),
  not curl — curl tolerates malformed multipart that browsers/VLC reject.
- Keep the app running through a 10–15 s sustained stream when testing the
  server; single-request checks miss mid-stream deaths.

## Guidelines

- Follow the existing style: C++11 for the library, Swift for the app,
  explicit `\r\n` in HTTP output (never multiline string literals — Swift
  strips the final newline, corrupting header terminators).
- Don't reformat unrelated code; keep commits focused.
- Update `README.md` for user-visible changes; add attribution to `NOTICE`
  when you bring in third-party code.
- Test on hardware before opening a PR — CI runs only the no-hardware suite
  (stub camera + smoke build), so hardware-dependent changes still need a
  real-camera check; a "works on my machine" note with actual fps numbers is
  the norm.

## Licensing

GPL-2.0-or-later (see `LICENSE` and `NOTICE`). The protocol tables in
`src/ps3eye.cpp` derive from the Linux kernel's `ov534` driver (GPL-2.0-or-
later, © Antonio Ospite / Jim Paris / Jean-François Moine) via
inspirit/PS3EYEDriver (MIT new code). Reference copies in `reference/` keep
their own upstream licenses. By contributing you agree your changes are
licensed under GPL-2.0-or-later (or any later version).
