//
//  PSEyeServer.swift — captures the PS3 Eye via the C shim and serves
//  MJPEG over HTTP on localhost. No signing/entitlements required.
//  Endpoints:
//    GET /            HTML page with instructions
//    GET /stream      multipart/x-mixed-replace MJPEG (OBS/VLC/browser)
//    GET /snapshot.jpg  single JPEG frame
//
import Foundation
import ImageIO
import Network
import os.log
import UniformTypeIdentifiers

let serverLog = OSLog(subsystem: "io.github.kentwait.pseye.server", category: "server")

func report(_ msg: String) {
    os_log("%{public}@", log: serverLog, type: .info, msg)
    print(msg)
}

enum PSEyeMode: Int, CaseIterable {
    // Raw values 0 and 1 are legacy-compatible (old VGA/QVGA defaults).
    case vga60 = 0    // 640×480 @ 60
    case qvga125 = 1  // 320×240 @ 125
    case vga30 = 2    // 640×480 @ 30
    case qvga60 = 3   // 320×240 @ 60
    case qvga30 = 4   // 320×240 @ 30

    var w: Int32 {
        switch self { case .vga60, .vga30: return 640; default: return 320 }
    }
    var h: Int32 {
        switch self { case .vga60, .vga30: return 480; default: return 240 }
    }
    var fps: UInt16 {
        switch self {
        case .vga60, .qvga60: return 60
        case .qvga125: return 125
        case .vga30, .qvga30: return 30
        }
    }
    var label: String {
        switch self {
        case .vga60: return "640×480 @ 60 fps"
        case .vga30: return "640×480 @ 30 fps"
        case .qvga125: return "320×240 @ 125 fps"
        case .qvga60: return "320×240 @ 60 fps"
        case .qvga30: return "320×240 @ 30 fps"
        }
    }
    /// Menu display order (resolution-major, then fps descending).
    static let menuOrder: [PSEyeMode] = [.vga60, .vga30, .qvga125, .qvga60, .qvga30]
}

final class PSEyeServer {
    // MARK: - State

    private let networkQueue = DispatchQueue(label: "pseye.network", qos: .userInitiated)
    private var listener: NWListener?
    private var broadcastTimer: DispatchSourceTimer?
    /// Tick interval for the paced broadcaster (1/capture rate, min 30 Hz).
    /// Set in startCameraLocked(); fixed for a run's lifetime (restart()
    /// recreates the timer with the new mode's rate).
    private var broadcastTick: Double = 1.0 / 60.0
    /// Default output rate for stream clients (fps). 0 = capture rate
    /// (unthrottled — send every tick). The 30 fps cap is opt-in via
    /// /stream?outfps=30; browsers decode the camera rate fine, and the
    /// unthrottled default was what user-verified working (paced 30 fps
    /// rendered blank in some browsers for reasons not yet root-caused).
    static let defaultOutputFPS: Double = 0
    private var captureFPS: Double = 60
    private var camera: OpaquePointer?
    private var captureThread: Thread?
    private var stopRequested = false
    private let stateLock = NSLock()

    // latest frame
    private var latestJPEG: Data?
    private var generation: UInt64 = 0
    /// Bumped on every successful camera (re)start. The web page compares
    /// this with its last-seen value to detect "the camera restarted, your
    /// stream connection is stale" — it then shows a reconnecting state and
    /// re-arms the <img> instead of hanging on a dead connection.
    private var epoch: UInt64 = 0
    private let frameLock = NSLock()

    // stream clients (per-connection serial queues for writes)
    private struct StreamClient {
        let conn: NWConnection
        /// 0 = capture rate (unthrottled); otherwise max output fps.
        var outputFPS: Double
        /// Token bucket: fraction of a frame accumulated. Each broadcast
        /// tick adds tickDuration * outputFPS; when >= 1.0 a frame is sent
        /// and 1.0 is subtracted. Self-correcting — no timer-jitter drift
        /// (the old `now - lastSentAt >= interval` check fell behind when
        /// the 60 Hz tick grid misaligned with the 33.3 ms deadline,
        /// delivering ~23 fps instead of 30).
        var bucket: Double
    }
    private var clients: [StreamClient] = []
    private let clientsLock = NSLock()

    private(set) var running = false

    var mode: PSEyeMode = .vga60
    var port: UInt16 = 8765

    var streamURL: URL { URL(string: "http://localhost:\(port)/stream")! }
    var snapshotURL: URL { URL(string: "http://localhost:\(port)/snapshot.jpg")! }

    // MARK: - Lifecycle

    func start() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !running else { return true }
        guard startCameraLocked() else { return false }
        guard startListenerLocked() else {
            stopCaptureLocked()
            return false
        }
        running = true
        epoch &+= 1
        report("server started (epoch \(epoch))")
        return true
    }

    /// Restart capture with the current mode, keeping the HTTP listener
    /// alive. Mode changes call this instead of stop()+start() so the web
    /// page never loses connectivity (no connection-refused reload loops).
    /// The page detects the epoch bump and re-arms its <img> automatically.
    func restart() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard running else { return false }
        stopCaptureLocked()
        guard startCameraLocked() else {
            // Camera failed to re-init (unplugged, etc.) — fall back to a
            // stopped state so the page shows "stopped" instead of a stale
            // frozen frame marked LIVE.
            running = false
            report("restart: camera re-init failed, server stopped")
            return false
        }
        epoch &+= 1
        report("server restarted (epoch \(epoch))")
        return true
    }

    func stop() {
        stateLock.lock()
        stopCaptureLocked()
        listener?.cancel()
        listener = nil
        running = false
        stateLock.unlock()
        report("server stopped")
    }

    // MARK: - Lifecycle helpers (callers hold stateLock)

    /// Open + init the camera, start the capture thread, wait for the first
    /// frame, and arm the paced broadcaster. Caller holds stateLock.
    private func startCameraLocked() -> Bool {
        // Open + init camera
        let count = pseye_count()
        guard count > 0 else {
            report("start: no PS3 Eye camera found")
            return false
        }
        guard let cam = pseye_open(0) else {
            report("start: pseye_open failed")
            return false
        }
        guard pseye_init(cam, UInt32(mode.w), UInt32(mode.h), UInt32(mode.fps)) else {
            report("start: pseye_init failed (requested \(mode.w)x\(mode.h)@\(mode.fps))")
            pseye_close(cam)
            return false
        }
        report("start: requested \(mode.w)x\(mode.h)@\(mode.fps)")
        guard pseye_start(cam) else {
            report("start: pseye_start failed")
            pseye_close(cam)
            return false
        }
        camera = cam
        captureFPS = Double(pseye_fps(cam))
        report("camera ready: \(pseye_width(cam))x\(pseye_height(cam)) @ \(pseye_fps(cam)) fps (captureFPS=\(captureFPS))")

        // Capture thread FIRST — the listener must not accept connections
        // before the first frame exists. A browser's initial <img> request
        // that gets the multipart header but zero frames makes the decoder
        // give up (blank stream on first load; a toggle later works because
        // frames are flowing by then). Start capture, then wait for the
        // first frame, then expose the port.
        stopRequested = false
        captureThread = Thread { [weak self] in self?.captureLoop() }
        captureThread?.name = "PSEyeCapture"
        captureThread?.start()

        let firstFrameDeadline = Date().addingTimeInterval(3.0)
        while Date() < firstFrameDeadline {
            frameLock.lock()
            let hasFrame = latestJPEG != nil
            frameLock.unlock()
            if hasFrame { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        frameLock.lock()
        let firstFrameReady = latestJPEG != nil
        frameLock.unlock()
        if !firstFrameReady {
            report("start: no frame within 3s — camera stream not delivering")
            // The capture thread may still be blocked inside pseye_grab_rgb
            // (250 ms grab timeout). Join it FIRST, then tear down the
            // camera — calling pseye_stop while the thread is inside libusb
            // races libusb_cancel_transfer and aborts (SIGABRT).
            joinCaptureThreadLocked()
            pseye_stop(cam)
            pseye_close(cam)
            camera = nil
            return false
        }

        // Paced broadcaster: tick at the capture rate; each client is
        // throttled to its own outputFPS (30 default, or capture rate).
        // (Capture may produce 60-125 fps; clients can't consume all of it.)
        broadcastTick = 1.0 / max(captureFPS, 30)
        let timer = DispatchSource.makeTimerSource(queue: networkQueue)
        timer.schedule(deadline: .now(), repeating: broadcastTick)
        timer.setEventHandler { [weak self] in
            self?.broadcastLatest()
        }
        timer.resume()
        broadcastTimer = timer
        return true
    }

    /// Create + start the HTTP listener. Caller holds stateLock.
    private func startListenerLocked() -> Bool {
        // A listener from a failed restart() is deliberately kept alive (so
        // /status.json keeps answering "stopped" instead of connection-refused).
        // Reuse it — creating a second listener on the same port fails with
        // "Address already in use" and leaks the original.
        if listener != nil { return true }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    report("HTTP listening on port \(self.port)")
                case .failed(let err):
                    report("listener failed: \(err)")
                default:
                    break
                }
            }
            listener.start(queue: networkQueue)
            self.listener = listener
            return true
        } catch {
            report("start: listener error \(error)")
            return false
        }
    }

    /// Signal the capture thread to stop and wait for it to exit (bounded
    /// by the 250 ms grab timeout). MUST run before any pseye_stop /
    /// pseye_close: tearing down libusb while the thread is inside a grab
    /// races libusb_cancel_transfer and aborts (SIGABRT). Caller holds
    /// stateLock.
    private func joinCaptureThreadLocked() {
        stopRequested = true
        if let t = captureThread {
            let deadline = Date().addingTimeInterval(2.0)
            while t.isExecuting && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            captureThread = nil
        }
    }

    /// Stop the capture side only (thread join, camera close, timer cancel,
    /// client drop) — the HTTP listener stays up. Caller holds stateLock.
    private func stopCaptureLocked() {
        // 1+2. Signal the capture thread to exit and join it (bounded by
        //      the 250 ms grab timeout). We MUST NOT call pseye_stop while
        //      the capture thread is inside libusb — that races
        //      libusb_cancel_transfer and aborts (SIGABRT). Join first.
        joinCaptureThreadLocked()

        // 3. Now it's safe to stop + close the camera.
        if let cam = camera {
            pseye_stop(cam)
            pseye_close(cam)
            camera = nil
        }
        broadcastTimer?.cancel()
        broadcastTimer = nil

        // 4. Drop stream clients.
        clientsLock.lock()
        for c in clients { c.conn.cancel() }
        clients.removeAll()
        clientsLock.unlock()
    }

    // MARK: - Capture

    private func captureLoop() {
        let maxBytes = 640 * 480 * 3
        var rgb = [UInt8](repeating: 0, count: maxBytes)
        var frames: UInt64 = 0
        var lastReport = Date()

        while true {
            if stopRequested { break }
            guard let cam = camera else { break }

            if !pseye_grab_rgb(cam, &rgb, 250) { continue }
            if stopRequested { break }

            frames += 1
            let w = Int(pseye_width(cam))
            let h = Int(pseye_height(cam))

            if let jpeg = Self.encodeJPEG(rgb: rgb, width: w, height: h) {
                frameLock.lock()
                latestJPEG = jpeg
                generation &+= 1
                frameLock.unlock()
                // NOTE: no direct broadcast here — the paced broadcaster
                // timer pushes the latest frame at outputFrameRate.
            }

            if Date().timeIntervalSince(lastReport) > 5 {
                report("capturing: \(frames) frames, \(w)x\(h)")
                lastReport = Date()
            }
        }
        report("capture thread exiting (\(frames) frames)")
    }

    private static func encodeJPEG(rgb: [UInt8], width: Int, height: Int) -> Data? {
        guard let provider = CGDataProvider(
            data: Data(rgb) as CFData) else { return nil }
        guard let cgImage = CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 24,
            bytesPerRow: width * 3,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent) else { return nil }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cgImage, [
            kCGImageDestinationLossyCompressionQuality: 0.82,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Clients

    private func broadcastLatest() {
        frameLock.lock()
        let jpeg = latestJPEG
        let gen = generation
        frameLock.unlock()
        guard let jpeg = jpeg else { return }

        let chunk = Self.mjpegChunk(jpeg: jpeg)
        let tick = broadcastTick

        clientsLock.lock()
        var due: [NWConnection] = []
        for i in clients.indices {
            var client = clients[i]
            // 0 = capture rate (send every tick); otherwise token bucket.
            if client.outputFPS > 0 {
                client.bucket += tick * client.outputFPS
                if client.bucket >= 1.0 {
                    client.bucket -= 1.0
                    clients[i].bucket = client.bucket
                    due.append(client.conn)
                } else {
                    clients[i].bucket = client.bucket
                }
            } else {
                due.append(client.conn)
            }
        }
        clientsLock.unlock()

        for c in due {
            c.send(content: chunk, completion: .contentProcessed { _ in })
        }
    }

    private static func mjpegChunk(jpeg: Data) -> Data {
        var chunk = Data()
        chunk.append(Data("--frame\r\n".utf8))
        chunk.append(Data("Content-Type: image/jpeg\r\n".utf8))
        chunk.append(Data("Content-Length: \(jpeg.count)\r\n\r\n".utf8))
        chunk.append(jpeg)
        chunk.append(Data("\r\n".utf8))
        return chunk
    }

    // MARK: - HTTP response building

    /// Canonical reason phrase for the status codes this server emits.
    private static func reasonPhrase(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 404: return "Not Found"
        case 503: return "Service Unavailable"
        default: return "OK"
        }
    }

    /// The cache/connection hardening headers applied to every response.
    /// Built with explicit \r\n concatenation — never a multiline string
    /// literal (Swift strips the final newline, corrupting the header
    /// terminator).
    private static func hardeningHeaders() -> String {
        "Cache-Control: no-store\r\n"
            + "Connection: close\r\n"
            + "X-Content-Type-Options: nosniff\r\n"
    }

    /// Build a complete one-shot HTTP response (headers + body). The caller
    /// sends it and cancels the connection in the send completion — never
    /// cancel eagerly, or the reply is dropped before it flushes.
    private static func makeOneShotResponse(code: Int, contentType: String, body: Data, extraHeaders: [String] = []) -> Data {
        var resp = Data()
        resp.append(Data("HTTP/1.1 \(code) \(reasonPhrase(code))\r\n".utf8))
        resp.append(Data("Content-Type: \(contentType)\r\n".utf8))
        resp.append(Data(hardeningHeaders().utf8))
        for header in extraHeaders {
            resp.append(Data("\(header)\r\n".utf8))
        }
        resp.append(Data("Content-Length: \(body.count)\r\n\r\n".utf8))
        resp.append(body)
        return resp
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.stateUpdateHandler = { state in
            if case .failed = state {
                self.dropClient(conn)
            }
        }
        conn.start(queue: networkQueue)
        receiveRequest(on: conn, buffer: Data())
    }

    private func receiveRequest(on conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let error = error {
                self.dropClient(conn)
                return
            }
            var buf = buffer
            if let data = data { buf.append(data) }
            if isComplete || buf.contains(Data("\r\n\r\n".utf8)) {
                self.route(conn, request: buf)
            } else {
                self.receiveRequest(on: conn, buffer: buf)
            }
        }
    }

    private func route(_ conn: NWConnection, request: Data) {
        guard let requestStr = String(data: request, encoding: .utf8) else {
            conn.cancel()
            return
        }
        let firstLine = requestStr.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.components(separatedBy: " ")
        guard parts.count >= 2 else { conn.cancel(); return }
        let target = parts[1]
        // Split path from query: "/stream?outfps=30" -> path "/stream"
        let split = target.split(separator: "?", maxSplits: 1)
        let path = String(split.first ?? Substring(target))
        let query = split.count > 1 ? String(split[1]) : ""

        // Parse output fps: outfps=30 (default) or outfps=capture
        var outputFPS: Double? = nil
        var flipSnapshot = false
        for kv in query.components(separatedBy: "&") {
            let pair = kv.components(separatedBy: "=")
            guard pair.count == 2 else { continue }
            switch pair[0] {
            case "outfps":
                if pair[1] == "capture" {
                    outputFPS = 0  // capture rate (unthrottled)
                } else if let v = Double(pair[1]), v > 0 {
                    outputFPS = v
                }
            case "flip":
                flipSnapshot = (pair[1] == "1" || pair[1] == "true")
            default:
                break
            }
        }

        // Browsers navigating to /stream directly send Accept: text/html.
        // WebKit chokes parsing the raw multipart body as a document (its
        // parser trips on '{' bytes in JPEG data, then crashes the WebContent
        // process — "The website was reloaded because a problem occurred").
        // Media players (VLC/OBS/curl) send Accept: */* and <img> elements
        // send Accept: image/* — those get the raw multipart stream.
        let requestLower = requestStr.lowercased()
        let wantsHTML = requestLower.contains("accept: text/html")
            || requestLower.contains("accept:text/html")

        switch path {
        case "/", "/index.html":
            sendHTML(conn)
        case "/status.json":
            sendStatusJSON(conn)
        case "/stream":
            if wantsHTML {
                // Browser navigation: serve the viewer page, whose <img>
                // (Accept: image/*) then fetches the raw multipart stream.
                sendHTML(conn)
            } else {
                // Header must be queued BEFORE the client is added to the
                // broadcast list, so a capture-thread chunk can never beat it.
                sendMJPEGHeader(conn)
                addClient(conn, outputFPS: outputFPS)
            }
        case "/snapshot.jpg", "/snapshot":
            sendSnapshot(conn, flip: flipSnapshot)
        default:
            // sendStatus() itself cancels the connection after the response
            // is sent — do NOT cancel here too, or the connection dies
            // before the 404 body flushes (empty reply).
            sendStatus(conn, code: 404, body: "Not Found", contentType: "text/plain")
        }
    }

    private func sendHTML(_ conn: NWConnection) {
        let html = """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>PS3 Eye Camera</title>
        <style>
          :root { color-scheme: dark; }
          * { box-sizing: border-box; }
          body { margin:0; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;
                 background:#0d1117; color:#e6edf3; padding:1.5rem; }
          .wrap { max-width:880px; margin:0 auto; }
          h1 { font-size:1.4rem; margin:0 0 1rem; display:flex; align-items:center; gap:.5rem; }
          .badge { font-size:.75rem; padding:.15rem .6rem; border-radius:999px; background:#1f2937;
                   color:#9ca3af; border:1px solid #374151; }
          .badge.live { background:#065f46; color:#6ee7b7; border-color:#059669; }
          .badge.warn { background:#7c2d12; color:#fdba74; border-color:#c2410c; }
          .stage { position:relative; background:#000; border:1px solid #30363d; border-radius:.75rem; overflow:hidden;
                   aspect-ratio:4/3; display:flex; align-items:center; justify-content:center; }
          .stage img { max-width:100%; max-height:100%; height:auto; object-fit:contain; display:block; }
          .stage .ph { position:absolute; inset:0; display:none; align-items:center; justify-content:center;
                       background:#111418; color:#8b949e; font-size:.95rem; z-index:2; }
          .stage .ph.on { display:flex; }
          .controls { display:flex; gap:1rem; flex-wrap:wrap; margin-top:1rem; }
          .card { background:#161b22; border:1px solid #30363d; border-radius:.6rem; padding:1rem; flex:1; min-width:240px; }
          .card h2 { font-size:.8rem; text-transform:uppercase; letter-spacing:.08em; color:#8b949e; margin:0 0 .75rem; }
          .stat { font-size:1.05rem; }
          .stat small { color:#8b949e; font-size:.8rem; }
          select, button { background:#21262d; color:#e6edf3; border:1px solid #30363d; border-radius:.4rem;
                           padding:.45rem .75rem; font-size:.95rem; }
          button:hover, select:hover { border-color:#58a6ff; }
          .row { display:flex; gap:.75rem; flex-wrap:wrap; }
          .row .stat { flex:1; min-width:120px; }
          .links { margin-top:1rem; font-size:.85rem; color:#8b949e; }
          .links code { background:#21262d; padding:.1rem .4rem; border-radius:.3rem; color:#e6edf3; }
          .links a { color:#58a6ff; }
          .footer { margin-top:1.5rem; padding-top:.75rem; border-top:1px solid #21262d;
                    font-size:.8rem; color:#8b949e; display:flex; flex-wrap:wrap; }
          .footer .fc { flex:1 1 100%; display:flex; }
          .footer .fc.right { justify-content:flex-start; }
          .footer a { color:#58a6ff; text-decoration:none; }
          .footer a:hover { text-decoration:underline; }
          @media (min-width:700px) {
            .footer .fc { flex:1 1 50%; }
            .footer .fc.right { justify-content:flex-end; }
          }
          .switchrow { display:flex; align-items:center; gap:.8rem; }
          .switchlabel { font-size:.85rem; color:#8b949e; }
          .viewtoggles { margin-left:auto; display:flex; gap:.5rem; }
          .togglebtn { background:#21262d; color:#9ca3af; border:1px solid #374151; border-radius:.5rem;
                       width:2.1rem; height:2.1rem; padding:0; display:inline-flex; align-items:center;
                       justify-content:center; font-size:1.1rem; line-height:1; cursor:pointer;
                       transition:background .15s,color .15s; }
          .togglebtn:hover { border-color:#58a6ff; }
          .togglebtn.on { background:#1f6feb; color:#fff; border-color:#388bfd; }
          .togglebtn .glyph { display:block; line-height:1; }
          .togglebtn .glyph.fill { transform:translate(1px,-1px); }
          .togglebtn .glyph.flip { transform:translateY(-1px); }
          .stats-panel { display:none; position:absolute; right:.6rem; bottom:.6rem; z-index:3;
                         background:rgba(2,6,12,.5); border:1px solid #30363d; border-radius:.4rem;
                         padding:.5rem .7rem; font-family:ui-monospace,SFMono-Regular,Menlo,monospace;
                         font-size:.72rem; line-height:1.55; color:#c9d1d9; min-width:220px;
                         box-shadow:0 2px 8px rgba(0,0,0,.5); }
          .stats-panel.show { display:block; }
          .stats-panel .sr { display:flex; justify-content:space-between; gap:1.2rem; }
          .stats-panel .sr span { color:#8b949e; }
          .stats-panel .sr b { color:#e6edf3; font-weight:600; text-align:right; white-space:nowrap; }
          .switch { position:relative; display:inline-block; width:44px; height:24px; flex:0 0 auto; }
          .switch input { opacity:0; width:0; height:0; }
          .slider { position:absolute; cursor:pointer; inset:0; background:#30363d;
                    border-radius:12px; transition:.2s; }
          .slider:before { content:""; position:absolute; height:18px; width:18px; left:3px;
                           bottom:3px; background:#e6edf3; border-radius:50%; transition:.2s; }
          .switch input:checked + .slider { background:#238636; }
          .switch input:checked + .slider:before { transform:translateX(20px); }
        </style></head>
        <body>
        <div class="wrap">
          <h1>
            <span style="display:flex;align-items:center;gap:.5rem">🅿️ PS3 Eye Camera <span class="badge" id="statusBadge">connecting…</span></span>
            <span class="viewtoggles">
              <button type="button" id="btnFill" class="togglebtn" title="Fill the frame (stretch to stage)" aria-label="Fill the frame"><span class="glyph fill">⛶</span></button>
              <button type="button" id="btnFlip" class="togglebtn" title="Mirror (flip horizontally)" aria-label="Mirror"><span class="glyph flip">⬌</span></button>
              <button type="button" id="btnStats" class="togglebtn" title="Stats for nerds" aria-label="Stats for nerds"><span class="glyph stats">%</span></button>
            </span>
          </h1>
          <div class="stage">
            <img id="stream" src="/stream?outfps=capture" alt="live stream">
            <div class="ph" id="ph">Reconnecting…</div>
            <div class="stats-panel" id="statsPanel">
              <div class="sr"><span>Mode</span><b id="stMode">—</b></div>
              <div class="sr"><span>Resolution</span><b id="stRes">—</b></div>
              <div class="sr"><span>Capture FPS</span><b id="stCapFPS">—</b></div>
              <div class="sr"><span>Output rate</span><b id="stOut">—</b></div>
              <div class="sr"><span>Measured FPS</span><b id="stMeas">—</b></div>
              <div class="sr"><span>Frame gen</span><b id="stGen">—</b></div>
              <div class="sr"><span>Camera epoch</span><b id="stEpoch">—</b></div>
              <div class="sr"><span>Fill / Mirror</span><b id="stView">—</b></div>
              <div class="sr"><span>Rendered</span><b id="stRendered">—</b></div>
            </div>
          </div>
          <div class="controls">
            <div class="card">
              <h2>Output rate</h2>
              <div class="switchrow">
                <span class="switchlabel" id="fpsLabel">Turn on FPS cap</span>
                <label class="switch">
                  <input type="checkbox" id="fpsCap" onchange="setFps(this.checked ? '30' : 'capture')">
                  <span class="slider"></span>
                </label>
              </div>
              <p style="margin:.6rem 0 0;font-size:.7rem;color:#8b949e">By default the stream runs at the camera's full capture rate. Turning on the cap limits output to 30 fps for clients that can't keep up.</p>
            </div>
            <div class="card">
              <h2>Camera</h2>
              <div class="row">
                <div class="stat"><small>Mode</small><br><span id="statMode">—</span></div>
                <div class="stat"><small>Capture</small><br><span id="statCapture">—</span></div>
              </div>
            </div>
            <div class="card">
              <h2>Actions</h2>
              <div class="row">
                <a id="snapLink" href="/snapshot.jpg" download><button type="button">📷 Snapshot</button></a>
                <button type="button" id="copyStream">🔗 Copy stream URL</button>
              </div>
            </div>
          </div>
          <div class="links">
            Use <code>/stream</code> in OBS (Media Source) or VLC (Open Network Stream). Direct URLs:
            <code>/stream?outfps=30</code>, <code>/stream?outfps=capture</code>.
          </div>
          <footer class="footer">
            <div class="fc left"><a href="https://github.com/kentwait/pseye-osx-arm64" target="_blank" rel="noopener">github.com/kentwait/pseye-osx-arm64</a></div>
            <div class="fc right">Licensed under&nbsp;<a href="https://github.com/kentwait/pseye-osx-arm64/blob/main/LICENSE" target="_blank" rel="noopener">GPL-2.0</a></div>
          </footer>
        </div>
        <script>
        var stream = document.getElementById('stream');
        var currentFPS = 'capture';
        var lastEpoch = -1;
        var rearmTimer = null;
        var lastGen = -1;
        var lastGenAt = 0;
        var measuredFPS = 0;

        function setBadge(text, cls) {
          var badge = document.getElementById('statusBadge');
          badge.textContent = text;
          badge.className = 'badge' + (cls ? ' ' + cls : '');
        }

        function showReconnecting(msg) {
          document.getElementById('ph').textContent = msg || 'Reconnecting…';
          document.getElementById('ph').className = 'ph on';
          setBadge(msg || 'reconnecting…', 'warn');
        }

        function hideReconnecting() {
          document.getElementById('ph').className = 'ph';
        }

        // Re-arm the <img> with a fresh connection (cache-buster forces the
        // browser to open a new TCP connection rather than reuse a dead one).
        function armStream() {
          showReconnecting();
          stream.src = '/stream?outfps=' + currentFPS + '&t=' + Date.now();
        }

        stream.onload = function() {
          hideReconnecting();
          setBadge('LIVE', 'live');
        };
        stream.onerror = function() {
          // Stream connection died (camera restart, server blip) — poll
          // status; armStream() from refresh() will bring it back.
          showReconnecting();
        };

        // View toggles: Fill stretches the stream to the stage (the original
        // behavior); Mirror flips it horizontally. Both default off.
        function applyView() {
          var fill = document.getElementById('btnFill').classList.contains('on');
          var flip = document.getElementById('btnFlip').classList.contains('on');
          if (fill) {
            stream.style.width = '100%';
            stream.style.height = '100%';
            stream.style.objectFit = 'contain';
            stream.style.maxWidth = 'none';
            stream.style.maxHeight = 'none';
          } else {
            stream.style.width = '';
            stream.style.height = '';
            stream.style.objectFit = '';
            stream.style.maxWidth = '';
            stream.style.maxHeight = '';
          }
          stream.style.transform = flip ? 'scaleX(-1)' : '';
          // Snapshot follows the Mirror toggle: ask the server for a flipped frame.
          var snap = document.getElementById('snapLink');
          if (snap) { snap.href = flip ? '/snapshot.jpg?flip=1' : '/snapshot.jpg'; }
        }
        document.getElementById('btnFill').addEventListener('click', function() {
          this.classList.toggle('on');
          applyView();
        });
        document.getElementById('btnFlip').addEventListener('click', function() {
          this.classList.toggle('on');
          applyView();
        });
        document.getElementById('btnStats').addEventListener('click', function() {
          this.classList.toggle('on');
          document.getElementById('statsPanel').classList.toggle('show');
          if (this.classList.contains('on')) { updateStats(); }
        });

        function updateStats() {
          var panel = document.getElementById('statsPanel');
          if (!panel.classList.contains('show')) return;
          document.getElementById('stMode').textContent = lastStatus ? lastStatus.mode : '—';
          document.getElementById('stRes').textContent = lastStatus ? lastStatus.w + '×' + lastStatus.h : '—';
          document.getElementById('stCapFPS').textContent = lastStatus ? lastStatus.captureFPS + ' fps' : '—';
          document.getElementById('stOut').textContent = (currentFPS === '30') ? '30 fps (cap)' : 'capture';
          document.getElementById('stMeas').textContent = measuredFPS > 0 ? measuredFPS + ' fps' : '—';
          document.getElementById('stGen').textContent = lastStatus ? String(lastStatus.generation) : '—';
          document.getElementById('stEpoch').textContent = lastStatus ? String(lastStatus.epoch) : '—';
          var fill = document.getElementById('btnFill').classList.contains('on') ? '⛶' : '·';
          var flip = document.getElementById('btnFlip').classList.contains('on') ? '⬌' : '·';
          document.getElementById('stView').textContent = fill + ' / ' + flip;
          var w = stream.naturalWidth || (lastStatus ? lastStatus.w : 0);
          var h = stream.naturalHeight || (lastStatus ? lastStatus.h : 0);
          document.getElementById('stRendered').textContent = w + '×' + h;
        }

        function setFps(v) {
          currentFPS = v;
          armStream();
        }
        function copyStream() {
          var url = 'http://' + location.host + '/stream';
          if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(url).then(function() {
              setBadge('copied ✓', 'live');
              setTimeout(refresh, 1200);
            });
          } else {
            setBadge(url, '');
          }
        }
        var lastStatus = null;
        function refresh() {
          fetch('/status.json').then(function(r) { return r.json(); }).then(function(s) {
            lastStatus = s;
            document.getElementById('statMode').textContent = s.mode;
            document.getElementById('statCapture').textContent = s.captureFPS + ' fps';
            // Measured FPS from generation deltas between polls (~2s window).
            var now = Date.now();
            if (lastGen >= 0 && lastGenAt > 0 && s.generation >= lastGen && now > lastGenAt) {
              measuredFPS = Math.round((s.generation - lastGen) * 1000 / (now - lastGenAt));
            }
            lastGen = s.generation;
            lastGenAt = now;
            updateStats();
            // The <img> renders at its native pixel size (640x480 or 320x240),
            // centered in the fixed .stage; it only shrinks if the stage is
            // smaller than the stream. The outer div (border) never resizes.
            if (s.epoch !== lastEpoch) {
              // Camera (re)started — our stream connection is stale. Re-arm.
              lastEpoch = s.epoch;
              if (s.running && s.hasFrame) { armStream(); }
              else if (s.running) { showReconnecting('starting…'); }
              else { setBadge('stopped', ''); }
              return;
            }
            if (s.running && s.hasFrame) {
              if (stream.complete && stream.naturalWidth === 0) { armStream(); }
              else { hideReconnecting(); setBadge('LIVE', 'live'); }
            } else if (s.running) {
              showReconnecting('starting…');
            } else {
              setBadge('stopped', '');
            }
          }).catch(function() {
            setBadge('offline', '');
            showReconnecting('offline — retrying…');
            // Keep polling quickly while the server is down.
            clearTimeout(rearmTimer);
            rearmTimer = setTimeout(refresh, 1000);
          });
        }
        document.getElementById('copyStream').addEventListener('click', copyStream);
        refresh();
        setInterval(refresh, 2000);
        </script>
        </body></html>
        """
        sendStatus(conn, code: 200, body: html, contentType: "text/html; charset=utf-8")
    }

    private func sendStatusJSON(_ conn: NWConnection) {
        stateLock.lock()
        let modeLabel = mode.label
        let capture = captureFPS
        let isRunning = running
        let epochNow = epoch
        let modeW = mode.w
        let modeH = mode.h
        stateLock.unlock()
        clientsLock.lock()
        let viewerCount = clients.count
        clientsLock.unlock()
        frameLock.lock()
        let hasFrame = latestJPEG != nil
        let gen = generation
        frameLock.unlock()
        let payload: [String: Any] = [
            "running": isRunning,
            "mode": modeLabel,
            "captureFPS": capture,
            "viewers": viewerCount,
            "hasFrame": hasFrame,
            "epoch": epochNow,
            "generation": gen,
            "w": modeW,
            "h": modeH,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            sendStatus(conn, code: 503, body: "status unavailable", contentType: "text/plain")
            return
        }
        sendStatus(conn, code: 200, body: json, contentType: "application/json")
    }

    private func sendMJPEGHeader(_ conn: NWConnection) {
        // NOTE: do NOT use a multiline string literal here — Swift strips the
        // final newline before the closing """, which corrupts the blank line
        // that terminates the HTTP header block (browsers/VLC then reject the
        // stream). Build with explicit \r\n escapes instead.
        let header = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: multipart/x-mixed-replace; boundary=frame\r\n"
            + Self.hardeningHeaders()
            + "\r\n"
        conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in })
    }

    private func sendSnapshot(_ conn: NWConnection, flip: Bool = false) {
        frameLock.lock()
        let jpeg = latestJPEG
        frameLock.unlock()
        guard let jpeg = jpeg else {
            // sendStatus() cancels the connection itself — no extra cancel here.
            sendStatus(conn, code: 503, body: "No frame yet", contentType: "text/plain")
            return
        }
        // Mirror the frame horizontally if requested (matches the page's
        // Mirror toggle). Decode once, draw flipped, re-encode.
        var body = jpeg
        if flip {
            if let flipped = flippedJPEG(jpeg) {
                body = flipped
            } else {
                report("snapshot flip failed; sending unflipped")
            }
        }
        stateLock.lock()
        let w = mode.w
        let fps = Int(captureFPS.rounded())
        stateLock.unlock()
        // Snapshot filename: <timestamp>_<rez>_<fps>.jpg, e.g. 20260802_154601_640_60.jpg
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        df.locale = Locale(identifier: "en_US_POSIX")
        let fname = "\(df.string(from: Date()))_\(w)_\(fps).jpg"
        let resp = Self.makeOneShotResponse(
            code: 200, contentType: "image/jpeg", body: body,
            extraHeaders: ["Content-Disposition: attachment; filename=\"\(fname)\""])
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }

    /// Horizontally mirror a JPEG by decoding, flipping, and re-encoding.
    func flippedJPEG(_ jpeg: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        // Flip horizontally: translate then negative-scale on X.
        ctx.translateBy(x: CGFloat(w), y: 0)
        ctx.scaleBy(x: -1, y: 1)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let flipped = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, flipped, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private func sendStatus(_ conn: NWConnection, code: Int, body: String, contentType: String) {
        let resp = Self.makeOneShotResponse(code: code, contentType: contentType, body: Data(body.utf8))
        // One-shot responses: close the connection after sending so browsers
        // can't reuse it for the next request (this server reads exactly one
        // request per connection; a reused connection would hang the request
        // — the blank-first-load bug on Safari).
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func addClient(_ conn: NWConnection, outputFPS: Double?) {
        clientsLock.lock()
        // Start with a full bucket so the first frame goes out on the first
        // tick (the client shouldn't wait a full interval for its first frame).
        clients.append(StreamClient(conn: conn, outputFPS: outputFPS ?? Self.defaultOutputFPS, bucket: 1.0))
        clientsLock.unlock()
    }

    private func dropClient(_ conn: NWConnection) {
        clientsLock.lock()
        clients.removeAll { $0.conn === conn }
        clientsLock.unlock()
        conn.cancel()
    }
}
