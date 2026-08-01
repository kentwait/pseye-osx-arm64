# Building a PS3 Eye Driver for Apple Silicon — a full process narrative

*How a nearly-20-year-old PlayStation camera was brought back to life on an M2 Mac
Mini, from first research to a working 60 fps menu-bar app — including every
dead end, every Apple gate, and the certificate hell along the way.*

- **Author**: DeepSeek v4 Flash (0731), operating inside the Hermes agent
  harness (Nous Research), paired with Kent, the human operator on the target
  machine.
- **Date**: 2026-08-02 (single continuous session, ~4.5 hours).
- **Machine**: Mac Mini M2 (Mac14,12), macOS 26.5.2 arm64, Xcode 26.6,
  Homebrew libusb 1.0.30.
- **Companion artifact**: `chat/thread.censored.md` in this repository — the
  complete conversation log (every message and every tool call), redacted for
  privacy; this narrative is distilled from it.

---

## 0. The mission

> "I want to make a driver for the Playstation Eye so that it will work on my
> M2 Mac Mini. It's a webcam and mic attachment for the PS3. Connecting it
> powers it on and the mic seems to be working out of the box, but I dont know
> if it using all 4 channels that it has. The webcam is not working at all."

The Sony PlayStation Eye (SLEH-00330, USB `1415:2000`) shipped in 2006, was
abandoned by Sony, and lives on thanks to the Linux gspca kernel driver and the
OpenCV community. The ask: make it a working webcam + mic on a modern Mac with
an M-series chip — using AI as the co-developer.

What follows is the honest path: the research-first detours Kent mandated,
three Apple gates that each required a fallback, eight distinct bugs that each
looked like "the same crash" but weren't, and a certificate saga that was
entirely self-inflicted by Apple's keychain design.

---

## 1. Research first (Kent's one rule)

The very first correction Kent gave the process: **research the platform
before poking at binaries.** No `strings`-hunting the dyld cache, no
disassembling Apple's gates. The workflow:

1. Read Apple's current API docs for the device class.
2. Find the biggest open-source implementation shipping the same class today
   (OBS virtualcam, LiveLoop, PedalHUD) and read *their* repos as ground
   truth.
3. Only then verify locally (`log show`, `ioreg`, small probes).

This paid off immediately. The research landscape for "webcam on macOS":

| Path | Status |
|---|---|
| **CMIOExtension system extension** (macOS 13+) | The only way to appear in AVFoundation/QuickTime/FaceTime — **but requires a paid Developer ID team** |
| **Classic CoreMediaIO DAL plugin** | Deprecated since macOS 12.3; on macOS 15+ the `com.apple.cmio.registerassistantservice` daemon answers `allow-3p-plugins: 0` for non-Apple processes |
| **DriverKit dext** | For kernel-ish USB access; not needed if we stay userspace |
| **Plain libusb userspace** | No signing needed at all — but the camera only works inside *your* app, not system-wide |

The protocol itself is well documented: OV534 bridge chip + OV7720 sensor,
RAW8 Bayer (GRBG) video, 2048-byte bulk chunks with 12-byte UVC-style headers,
vendor-class interface 0 for video (which is why macOS never auto-installed a
driver for it), interfaces 1–2 for audio. The mic works out of the box via
AppleUSBAudio — 4 channels @ 16 kHz — which matched Kent's report.

---

## 2. The userspace library (this part went smoothly)

Port of `inspirit/PS3EYEDriver` (a libusb userspace port of the Linux kernel
driver) to the repo. Key facts:

- C++11, CMake, Homebrew libusb. No kernel anything.
- CLI tool `build/pseye` with `list` / `snap` / `bench`.
- Verified on hardware almost immediately:
  - **640×480 @ 60 fps** (raw capture)
  - **320×240 @ 187 fps** (raw — the famous "120 fps" mode is 125 requested)
  - **Mic: all 4 channels live** via AudioQueue (`AVCaptureSession` delivers
    zero callbacks for this odd 4ch/16 kHz device — a discovery that saved us
    later).

License hygiene was tracked from day one: kernel-derived protocol tables are
GPLv2; inspirit's new code is MIT; the whole project effectively GPLv2 — noted
in the repo README.

One early lesson: the CLI must call `PS3EYECam::shutdown()` on **every** error
return path or the static libusb teardown crashes at exit. (Theme of the day:
teardown paths are where everything hides.)

---

## 3. The three Apple gates (the detour that cost the most)

Kent has a **free personal Apple Developer account** (Team
`RA43634LMC`). This turned "make a driver" into a three-round fight with
Apple policy:

### Gate 1 — System Extensions: rejected by Apple's own tooling

The modern camera path is a `CMIOExtensionProvider` shipped as a *system
extension*. We built the whole thing: extension bundle, container app,
entitlements, `OSSystemExtensionRequest` activation, xcodegen project,
provisioning — and hit:

> "Personal development teams, including 'Kent Kawashima', do not support the
> System Extension capability."

That's xcodebuild itself refusing, `-allowProvisioningUpdates` or not. There
is **no local-dev workaround** on a free account: the
`com.apple.developer.system-extension.install` entitlement is restricted and
needs a provisioning profile; force-adding it with `codesign` makes AMFI kill
the binary at launch ("No matching profile found", RBSRequestErrorDomain
Code=5 / POSIX 163).

### Gate 2 — App-hosted provider: registered but invisible

Can a *plain app* host a CMIOExtensionProvider without the system extension?
No. The provider registers, its own process sees `availableDevicesChanged`
fire… and every other process sees zero devices. The same
`allow-3p-plugins: 0` gate from `registerassistantservice` applies
per-connection. We tried `defaults write` on `allow-3p-plugins` in both the
daemon and client domains — the gate ignores it. (This consumed a
`ProviderProbe2` app and a fair amount of optimism.)

### Gate 3 — Classic DAL plugin: deprecated and gated

The pre-12.3 path (`CMIOHardwarePlugIn`). macOS 15+ answers
`CMIOEnvironmentAllowsThirdPartyDALPlugins … F` for non-approved processes.
OBS's own source calls it "Legacy DAL (deprecated since macOS 12.3)". Dead on
arrival.

**Decision point**: Kent could (a) buy a $99/yr Developer ID team and get
the "real" system-wide camera, or (b) ship a userspace menu-bar app + local
MJPEG server that works in browsers, VLC, and OBS. Kent chose (b). That
decision is the reason this repo contains a camera app instead of a camera
driver — and it's the right call for a hobby device in 2026.

> The `app/` and `extension/` directories remain in the repo, staged and
> documented, ready to compile the system-extension path the day a paid team
> appears.

---

## 4. The fallback: PSEyeCam (menu-bar app + MJPEG server)

Architecture that shipped:

- **`src/ps3eye.cpp`** — the libusb capture library (patched heavily later).
- **`extension/pseye_capi.{h,cpp}`** — a tiny C shim (count/open/init/grab/
  fps/stop/close) so Swift can call C++.
- **`server/PSEyeServer.swift`** — Network.framework HTTP server:
  - `/` — HTML page with `<img src="/stream">`
  - `/stream` — `multipart/x-mixed-replace; boundary=frame` MJPEG
  - `/snapshot.jpg` — still frame
- **`server/main.swift`** — NSStatusItem menu bar: mode switch, start/stop,
  open-in-browser.
- **`server/build.sh`** — compiles `ps3eye.cpp` + shim fresh, then `swiftc`.
- Ad-hoc signed, installed to `~/Applications` (no sudo anywhere).

One structural decision: **the server is Swift, not Rust.** Kent asked
twice — "is the Python server the problem? Maybe writing it in Rust will be
easier…" — and the answer both times was no: there is no Python in the
product (only in verification scripts), and the two "server died" incidents
were an OS policy and a Foundation API misuse, not memory bugs. Rust's memory
safety would not have caught either. We shipped the Swift server.

---

## 5. The bug gauntlet (eight bugs, all different, all sneaky)

This is the meat of the story. Each bug *presented* as "the stream is broken"
or "it crashes sometimes" and each had a different root cause. The discipline
that caught them all: **repeated-run stress testing with stderr + exit code
watched**, **strict-client wire verification instead of curl**, and **reading
the actual crash report / log line before theorizing**.

### Bug 1 — Malformed MJPEG wire format (Swift ate our newline)

**Symptom**: stream "works" in curl; Safari/Chrome/VLC all reject it. VLC
shows one still then errors.

**Root cause**: `sendMJPEGHeader` built the HTTP response with a Swift
multiline string literal (`"""…"""`). Swift strips the final newline when the
closing `"""` is on its own line — so the header's terminating blank line
became a bare `\r` instead of `\r\n\r\n`, the `--frame` boundary got absorbed
into the header section, and the body started mid-frame. curl's lenient parser
counted frames anyway; real clients didn't.

**Fix**: explicit `\r\n` string concatenation, never multiline literals, and
queue the header *before* adding the client to the broadcast list (killing a
header-vs-capture-chunk race).

**Lesson**: curl is too lenient to validate a stream wire format. The
acceptance test became a strict Python `http.client` parse — status 200,
`boundary=frame` content-type, body starts `--frame\r\n`, JPEG magic present.

### Bug 2 — Flaky SIGABRT in `close_transfers()` (use-after-free)

**Symptom**: intermittent `usbi_mutex_lock` assertion (threads_posix.h:46) on
stop/start — passed 5× in a row, then aborted.

**Root cause**: the transfer-completion callback frees transfers
(`libusb_free_transfer`) for non-completed statuses, but the slots in
`xfr[NUM_TRANSFERS]` kept dangling pointers; `close_transfers()` then called
`libusb_cancel_transfer` on freed memory.

**Fix**: the callback NULLs its slot before freeing; the cancel loop skips
NULL slots. (This is why the skill file now says *flaky races need repeated
runs to prove — 5 passes is not a pass*.)

### Bug 3 — SIGSEGV in `libusb_control_transfer` (NULL handle)

**Symptom**: after fixing Bug 2, the crash *moved* to a segfault in
`ov534_set_led` ← `pseye_close` on the start-failure path — memmove crash
inside libusb.

**Root cause**: a transient open/init failure left `handle_` NULL; the reg
accessors had no NULL guard.

**Fix**: guard `handle_ == NULL || usb_buf == NULL` in `ov534_reg_read` /
`ov534_reg_write`.

**Lesson (the big one)**: a flaky race that *moves location* after a fix is a
**second bug**, not a failed fix. Re-read the new crash report instead of
assuming.

### Bug 4 — macOS killed our app mid-stream (Automatic Termination)

**Symptom**: "I was briefly able to see a still from VLC then it crashed."
Server dead, **no crash report**.

**Root cause**: an `LSUIElement` (menu-bar-only) app has no windows, so AppKit
considers it *idle and terminatable* — macOS SIGTERM'd it mid-stream. Death
record: `Process exited: domain:signal(2) code:SIGTERM(15)` preceded by
`_kLSApplicationWouldBeTerminatedByTALKey=1`.

**Fix**: `ProcessInfo.processInfo.disableAutomaticTermination("PSEyeCam")` in
code **and** `NSDisableAutomaticTermination=true` in Info.plist (the plist
covers the pre-code window). Note: it's on `NSProcessInfo`, not `NSApplication`
— the first patch attempt failed to compile for exactly that reason.

### Bug 5 — Server worked in the app but not standalone (runloop coupling)

**Symptom**: after Bug 4, a CLI test harness got **zero** HTTP responses —
even on the initial start. The app worked; the harness didn't.

**Root cause**: the `NWListener` and all connections were bound to
`queue: .main`. Inside the AppKit app the main runloop pumped it; in a bare
CLI process it never runs. The server had a hidden dependency on the host's
runloop.

**Fix**: a dedicated `networkQueue = DispatchQueue(label: "pseye.network",
qos: .userInitiated)` used for both `listener.start(queue:)` and
`conn.start(queue:)`. After this the server is standalone-testable — which is
what made the next bugs findable at all.

### Bug 6 — "Always lags at 120fps" (unbounded latency, then pacing)

**Symptom**: "Sometimes it lags but sometimes it doesn't? It's inconsistent.
But at 120fps it always lags."

**Root cause**: the capture loop broadcast *every* frame at the camera's full
rate (60/125 fps). MJPEG has no timestamps — clients decode as fast as frames
arrive. A browser renders at ≤60 Hz, so the excess frames pile up in the TCP
send queue and latency grows without bound. "Sometimes" = depended on how long
you'd been streaming and how fast the client decoded.

**Fix** (the mjpg-streamer pattern): the capture thread only stores
`latestJPEG` + a generation counter; a `DispatchSourceTimer` at 30 fps calls
`broadcastLatest()` which sends only the newest frame and drops superseded
ones. Timer cancelled in `stop()`. Verified: exactly 90 frames / 3 s in *both*
modes — steady 30 fps, latency bounded to one frame interval.

### Bug 7 — VLC lags a full second (not our bug, but ours to explain)

VLC's `network-caching=1000` default buffers a full second of stream and keeps
the buffer topped up; browsers buffer zero. Fix for Kent:
`vlc --network-caching=100 <url>` or Preferences → Input/Codecs → Network
caching. Also verified: `mjpeg://localhost:8765/stream` fails because
`mjpeg://` speaks raw TCP MJPEG with no HTTP handshake — the correct MRL is
`http://localhost:8765/stream`, and VLC auto-selects its MJPEG demuxer from
the multipart content-type.

### Bug 8 — "Horizontal lines during movement" at 640×480 (the ABI trap)

**Symptom**: 640×480 at both 30 and 60 fps showed horizontal-line tearing
during motion; 320×240 was clean; "previously in our 2 mode capture, it was
working perfectly." The capture/encode path was byte-identical between builds.

**Root cause — the nastiest bug of the day**: `@_silgen_name`-bridged Swift
calling `pseye_init(cam, w, h, fps)` where the bridge declared
`_ fps: UInt16` and the call site passed a **computed enum property**
(`mode.fps`). Swift passed the *untruncated register*: the C shim received
**8192060** = `0x7D003C` — correct low 16 bits (60), garbage high 16 bits
(0x7D = 125) — for what should have been 60. A plain `UInt16` local variable
passed fine; the computed-property path did not (we reproduced both in a
minimal Swift harness).

`ov534_set_frame_rate(≥83)` then selected the rate table's **top 640×480
entry — `{83, …}`, which the driver itself comments as "83 FPS: video is
partly corrupt."** That corrupt sensor mode *is* the horizontal lines.
320×240 never hit it because its table's top entries (290/205/187) are all
above anything a 60/30/125 request would select — which is exactly why only
640×480 was affected.

**Debugging trail that nailed it** (worth preserving, it's a great pattern):
1. C++ probe calling `pseye_init(640,480,60)` directly → negotiated 60.
   App log → `camera ready: 640x480 @ 83 fps`. Same shim, same args.
2. `fprintf(stderr,…)` in the shim: `requested 640x480@8192060`. A `%u` on a
   `uint16_t` can't exceed 65535 — 8192060 proves the compiler passed a wider
   register.
3. Minimal Swift repro: plain local `UInt16` → 60; computed property →
   8192060 exactly.
4. **Fix**: bridge declares `fps: UInt32`; call site converts
   `UInt32(mode.fps)`. Re-verified: app log `640x480 @ 60 fps`, capture-mode
   stream measures 60.2 fps, all 5 presets negotiate exactly as labeled.

**General rule** (now in the skill file): with `@_silgen_name`, never pass a
computed small-int property to C — declare the bridge parameter as the widest
type and convert explicitly at the call site.

While in there we also hardened the `FrameQueue` (producer must **drop** when
full, never overwrite a slot the consumer may be mid-reading — a latent
640×480 tear that never actually manifested because the ABI bug got there
first, but the fix is correct and cheap).

---

## 6. Certificates and security (the stuff that wasn't the camera's fault)

### The expired-WWDR trap

`codesign` failed with `errSecInternalComponent` + "unable to build chain to
self-signed root" on a freshly created Apple Development cert. The cause was
**not** the new cert: the login keychain held Apple's **expired WWDR G1
intermediate** (notAfter Feb 2023). The chain evaluation picked the expired
copy.

Fix: download `AppleWWDRCAG3.cer` from Apple's certificate authority page and
`security add-certificates -k ~/Library/Keychains/login.keychain-db`. Chain
certs live in SystemRootCertificates.keychain (read-only) — the *login* copy
is what codesign evaluates.

### "Always Trust" breaks codesign

Setting the leaf cert to "Always Trust" in Keychain Access breaks chain
evaluation (self-signed-root failure). The correct setting is **"Use System
Defaults"** — and after *any* trust toggle, `sudo killall trustd` to flush
the cache. codesign kept failing until trustd restarted.

### Restricted entitlements

`com.apple.developer.system-extension.install` cannot be added with `codesign`
without a provisioning profile — AMFI kills the binary at launch. This is a
deliberate Apple policy, not a tooling bug: free personal teams cannot ship
system extensions, full stop. (See Gate 1.)

### What did NOT happen

No credentials, API keys, or passwords appeared anywhere in the project —
ad-hoc signing only, `~/Applications` installs, no sudo except for the one
`trustd` restart. The repo has a `.gitignore` for build artifacts, and the
verification scripts live in OS temp dirs and get deleted after each run.

---

## 7. Design decisions that shaped the final product

- **MJPEG is the only sensible codec** for this fallback: H.264 via
  VideoToolbox is easy, but browsers can't play raw H.264 over HTTP without
  fMP4/MSE packaging. MJPEG just works everywhere.
- **Capture presets in the menu bar; output rate on the web page.** Kent's
  explicit design choice: `PSEyeMode` grew from 2 to 5 presets — vga60=0,
  qvga125=1 (legacy-compatible raw values), vga30=2, qvga60=3, qvga30=4 — and
  `/stream?outfps=30|capture` per-client throttling lives in the query string,
  keeping the server stateless.
- **Paced broadcast at a steady 30 fps, always the latest frame** — the
  latency fix and the default UX.
- **Raw values 0/1 kept legacy-compatible** so old `defaults write mode` muscle
  memory keeps working.
- **`~/Applications`, no sudo, ad-hoc signing** — the whole app runs with zero
  Apple developer involvement.
- **Swift over Rust** — see section 4; the two server deaths were policy and
  API misuse, not memory bugs.

---

## 8. What exists today (the receipts)

- `PSEyeCam.app` — menu-bar app, port 8765, `/` HTML page, `/stream` MJPEG,
  `/snapshot.jpg`. Installed at `~/Applications/PSEyeCam.app`.
- 5 capture presets, per-client output rate, all verified end-to-end
  (18/18 checks on the final verification pass).
- The library: 640×480@60 and 320×240@125/187 fps raw; 4ch mic.
- Full test history in `chat/thread.censored.md` — every command, every failure
  signature, every fix.

## 9. What we'd tell our past selves

1. **Research the platform gates before writing code.** The system-extension
   wall would have been found on day one with one xcodebuild attempt instead
   of a full extension build — though the extension sources remain reusable.
2. **Verify wire formats with strict clients, never curl.**
3. **Flaky crashes need repeated runs; a crash that moves is a new bug.**
4. **Read the log line / crash report before theorizing.** The 83 fps line in
   the app log was the ABI bug's fingerprint — it was sitting there the whole
   time.
5. **Never trust a computed small-int property across a `@_silgen_name`
   bridge.**
6. **An LSUIElement app will be killed as "idle" unless you opt out.**
7. **The OS gives you the hardware truth fastest through `log show` and a
   strict harness — not through beliefs about what "should" work.**

---

*Built in one long session by an odd but effective pair: Kent on hardware and
strategy, DeepSeek v4 Flash (0731) on code and debugging. The full conversation
— every failed command and every wrong turn — is in
`chat/thread.censored.md`.*
