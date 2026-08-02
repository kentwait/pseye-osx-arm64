# pseye-osx-arm64 — PS3 Eye driver for macOS (Apple Silicon)

[![tests](https://github.com/kentwait/pseye-osx-arm64/actions/workflows/tests.yml/badge.svg)](https://github.com/kentwait/pseye-osx-arm64/actions/workflows/tests.yml)

Userspace driver for the **PlayStation Eye** (SLEH-00330, USB `1415:2000`) —
the PS3's 640×480@60 / 320×240@187 webcam and 4-channel microphone array —
on modern macOS (13+ / M-series).

## Status

| Component | Status |
|---|---|
| Mic (4ch @ 16kHz) | ✅ Works out of the box via Apple's USB audio driver (no driver needed) |
| Video capture library (`ps3eye.cpp` port, libusb) | ✅ 60 fps @ 640×480, 187 fps @ 320×240 |
| **Menu-bar app + MJPEG server** (recommended) | ✅ **Working** — live stream at http://localhost:8765/stream |
| CMIOExtension system extension | ⛔ Blocked for free Apple ID accounts (see below) |

> **⚠️ TL;DR:** this repo contains a **working capture
> library and a working app** — `PSEyeCam` streams the camera to any browser,
> VLC, or OBS via MJPEG over HTTP. It is **NOT** (yet) a system extension, so
> other macOS apps (QuickTime, FaceTime, Zoom, etc.) will **not** list the PS3
> Eye as a webcam in their device pickers. That "appears everywhere" behavior
> requires the CMIOExtension system-extension path below, which Apple only
> allows with a paid Developer ID.
>
> **👋 Call for contributors:** if you have a **paid Apple Developer ID
> ($99/yr)** and would like to make this into a real system extension, your
> help would be **highly appreciated** — the provider code in `extension/`
> and the container app in `app/` are already written and waiting for real
> signing. See [`CONTRIBUTING.md`](CONTRIBUTING.md) for the details.

## The working driver: `PSEyeCam` (menu-bar app + MJPEG server)

Apple's modern camera APIs (CMIOExtension) require either a paid Developer ID
or are gated by `com.apple.cmio.registerassistantservice` (`allow-3p-plugins: 0`).
For a personal driver on a free account, the practical approach is a small
menu-bar app that captures the camera directly (libusb) and serves **MJPEG over
HTTP on localhost** — works in browsers, VLC, OBS, and any app that can read a
network stream. No signing identity, no entitlements, no TCC permission needed.

### Build & run

```sh
./server/build.sh                      # builds build/cam/PSEyeCam.app (ad-hoc signed)
cp -R build/cam/PSEyeCam.app ~/Applications/
open ~/Applications/PSEyeCam.app       # 🅿️ menu-bar icon appears
```

### Tests

```sh
make test                     # canonical: server suite + app smoke (no hardware)
# or individually:
./tests/run_tests.sh          # server suite: real server + stub camera
./tests/smoke_app.sh          # builds PSEyeCam and verifies the app bundle
```

`make test` runs on every push and pull request via GitHub Actions
(`.github/workflows/tests.yml`) — no PS3 Eye plugged in required. (The smoke
step needs Homebrew libusb; the server suite alone does not.)

The suite compiles the real server code against a deterministic stub camera
(`tests/stub_camera.c`) — no hardware, no libusb — and covers the HTTP surface:
page + status endpoint shape, snapshot `Content-Disposition` naming, snapshot
mirroring (pixel-verified, including the `/snapshot` alias and `flip` query
spellings), `/stream` Accept routing + multipart framing + pacing (capture
rate, 30 fps cap, arbitrary rates, invalid `outfps` fallback), one-shot
`Connection: close` behavior, restart keeping the listener alive (epoch
bump), and graceful stop calling `pseye_stop` (LED off). The smoke test
builds the app and checks the binary, arm64 slice, bundled libusb, deep
codesign verification, and the key Info.plist values. Exit code is nonzero
on any failure.

### Use it

- Open `http://localhost:8765/` in a browser — live preview page.
  **Safari note**: don't navigate to `/stream` directly in Safari — it tries
  to parse the raw multipart stream as a script and floods the console with
  `SyntaxError: Unexpected token '{'` per frame. The root page (with the
  `<img>`) is the supported way; Chrome/Firefox handle direct `/stream`
  navigation fine.
- **OBS**: add a **Media Source** with URL `http://localhost:8765/stream`
  (set "Use Hardware Decoding When Available" off if black).
- **VLC**: Media → Open Network Stream → enter `http://localhost:8765/stream`
  verbatim (or `mjpeg://http://localhost:8765/stream`); then press Play.
  VLC is picky about the MRL — make sure you include the `/stream` suffix.
- **QuickTime**: File → New Movie Recording → camera menu → capture device
  won't list it (macOS only lists CMIO/AVFoundation cameras); use OBS/VLC instead.
- Single frame: `http://localhost:8765/snapshot.jpg`.

Menu-bar controls: capture mode (5 presets — 640×480@60, 640×480@30,
320×240@125, 320×240@60, 320×240@30), start/stop, open in browser. Port
defaults to 8765 (override with
`defaults write io.github.kentwait.pseye.cam port -int 9999`; mode with
`defaults write io.github.kentwait.pseye.cam mode -int 1`).

Stream pacing: the camera captures at its full rate (up to 125 fps), and by
default the HTTP stream runs at that capture rate, always pushing only the
latest frame. MJPEG carries no timestamps — flooding every captured frame
makes clients (browsers, VLC) build up an unbounded queue and lag behind
real time; sending only the latest frame keeps latency bounded. Clients
that can't keep up can opt into a 30 fps cap via `/stream?outfps=30` or the
"Turn on FPS cap" toggle on the page.

## Development tools

```sh
./build/pseye list                          # enumerate cameras
./build/pseye snap --count 3 --out out/     # capture PNG frames
./build/pseye bench --width 320 --fps 187 --seconds 3   # measure fps
swift tools/miccheck.swift 4                # per-channel mic levels
```

## Why not the classic "driver" approaches (research findings)

1. **Classic DAL plugin** (`CMIOHardwarePlugIn`): deprecated since macOS 12.3;
   on macOS 26 the system daemon `com.apple.cmio.registerassistantservice`
   answers `allow-3p-plugins: 0` for any non-Apple process.
2. **CMIOExtension system extension** (macOS 13+): the supported API, but
   system extensions require a Developer ID team — Apple's tooling rejects
   personal (free) teams: *"Personal development teams do not support the
   System Extension capability."* Paid Developer ID ($99/yr) unblocks it; the
   code in `extension/` + `app/` is ready for that path.
3. **App-hosted CMIOExtension provider** (no system extension): registers
   in-process, but the same `allow-3p-plugins: 0` gate hides it from other
   processes.

## Architecture

```
server/PSEyeServer.swift   capture thread + HTTP MJPEG server (Swift, Network.framework)
server/PageHTML.swift      root-page HTML/CSS/JS (served verbatim at /)
server/main.swift          menu-bar app (NSStatusItem, no entitlements)
extension/pseye_capi.{h,cpp}   C shim over the ps3eye library
src/ps3eye.{h,cpp}         OV534+OV7720 protocol (ported from Linux ov534 driver)
extension/Sources/*.swift  CMIOExtension provider (future paid-account path)
app/                       container app for the system-extension path
tools/                     grabber, mic checker, CMIO enumeration, probes
tests/                     stub-camera server suite + app smoke test (no hardware)
reference/                 fetched reference sources (OpenCV, inspirit, OBS, etc.)
```

## Credits & licensing

Licensed under the **GNU General Public License, version 2 or (at your
option) any later version** (GPL-2.0-or-later) — see `LICENSE` for the full
text and `NOTICE` for the complete attribution list.

- Protocol: Linux kernel `ov534` gspca driver (**GPL-2.0-or-later**,
  © Antonio Ospite, Jim Paris, Jean-Francois Moine), ported via
  inspirit/PS3EYEDriver (**MIT** for new code, GPLv2 for kernel-derived
  tables).
- `src/stb_image_write.h`: public domain (stb).
- Extension/DAL architecture modeled on OBS camera-extension and
  obs-mac-virtualcam (**GPLv2**) — no code copied, attribution in headers.
- This project's own code: **GPL-2.0-or-later** (the kernel-derived tables
  require GPL; "or later" keeps GPL-3.0 use open).

## About this project

This whole project was written by [me](https://github.com/kentwait) with 
**DeepSeek V4 Flash 0731** running inside the **Hermes** agent harness (Nous
Research), all in one long session. I just wanted to make the PS3 Eye camera
work on my Mac. The full story, including every dead end and wrong turn, is
in [`chat/BLOG.md`](chat/BLOG.md) with the complete conversation in
[`chat/thread.censored.md`](chat/thread.censored.md).
