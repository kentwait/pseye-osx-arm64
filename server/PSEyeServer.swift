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
        // The page document lives in PageHTML.swift (byte-identical move of
        // the former inline literal) so the server logic stays readable.
        sendStatus(conn, code: 200, body: PageHTML.value, contentType: "text/html; charset=utf-8")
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
