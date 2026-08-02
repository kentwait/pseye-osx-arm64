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
    /// Default output rate for stream clients (fps). MJPEG has no timestamps:
    /// pushing every captured frame (125 fps in QVGA mode) makes clients that
    /// can't decode that fast build up an unbounded TCP queue and lag behind.
    /// The web page can request /stream?outfps=30 or /stream?outfps=capture.
    static let defaultOutputFPS: Double = 30
    private var captureFPS: Double = 60
    private var camera: OpaquePointer?
    private var captureThread: Thread?
    private var stopRequested = false
    private let stateLock = NSLock()

    // latest frame
    private var latestJPEG: Data?
    private var generation: UInt64 = 0
    private let frameLock = NSLock()

    // stream clients (per-connection serial queues for writes)
    private struct StreamClient {
        let conn: NWConnection
        /// 0 = capture rate (unthrottled); otherwise max output fps.
        var outputFPS: Double
        var lastSentAt = Date.distantPast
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

        // Start HTTP listener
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
        } catch {
            report("start: listener error \(error)")
            pseye_stop(cam)
            pseye_close(cam)
            camera = nil
            return false
        }

        // Capture thread
        stopRequested = false
        captureThread = Thread { [weak self] in self?.captureLoop() }
        captureThread?.name = "PSEyeCapture"
        captureThread?.start()

        // Paced broadcaster: tick at the capture rate; each client is
        // throttled to its own outputFPS (30 default, or capture rate).
        // (Capture may produce 60-125 fps; clients can't consume all of it.)
        let tick = 1.0 / max(captureFPS, 30)
        let timer = DispatchSource.makeTimerSource(queue: networkQueue)
        timer.schedule(deadline: .now(), repeating: tick)
        timer.setEventHandler { [weak self] in
            self?.broadcastLatest()
        }
        timer.resume()
        broadcastTimer = timer

        running = true
        return true
    }

    func stop() {
        // 1. Signal the capture thread to exit.
        stateLock.lock()
        stopRequested = true
        stateLock.unlock()

        // 2. Wait for the capture thread to finish its current grab (the
        //    grab timeout is 250 ms) and exit. We MUST NOT call pseye_stop
        //    while the capture thread is inside libusb — that races
        //    libusb_cancel_transfer and aborts (SIGABRT). Join first.
        if let t = captureThread {
            let deadline = Date().addingTimeInterval(2.0)
            while t.isExecuting && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            captureThread = nil
        }

        // 3. Now it's safe to stop + close the camera.
        stateLock.lock()
        if let cam = camera {
            pseye_stop(cam)
            pseye_close(cam)
            camera = nil
        }
        listener?.cancel()
        listener = nil
        broadcastTimer?.cancel()
        broadcastTimer = nil
        stateLock.unlock()

        // 4. Drop stream clients.
        clientsLock.lock()
        for c in clients { c.conn.cancel() }
        clients.removeAll()
        clientsLock.unlock()

        running = false
        report("server stopped")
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
        let now = Date()

        clientsLock.lock()
        var due: [NWConnection] = []
        for i in clients.indices {
            let client = clients[i]
            // 0 = capture rate (send every tick); otherwise throttle to fps.
            let interval = client.outputFPS > 0 ? 1.0 / client.outputFPS : 0
            if now.timeIntervalSince(client.lastSentAt) >= interval {
                clients[i].lastSentAt = now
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
        for kv in query.components(separatedBy: "&") {
            let pair = kv.components(separatedBy: "=")
            guard pair.count == 2, pair[0] == "outfps" else { continue }
            if pair[1] == "capture" {
                outputFPS = 0  // capture rate (unthrottled)
            } else if let v = Double(pair[1]), v > 0 {
                outputFPS = v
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
            sendSnapshot(conn)
        default:
            sendStatus(conn, code: 404, body: "Not Found", contentType: "text/plain")
            conn.cancel()
        }
    }

    private func sendHTML(_ conn: NWConnection) {
        let html = """
        <!DOCTYPE html><html><head><meta charset="utf-8"><title>PS3 Eye</title></head>
        <body style="font-family:-apple-system,sans-serif;background:#111;color:#eee;padding:2rem">
        <h1>🅿️ PS3 Eye Camera</h1>
        <p><img id="stream" src="/stream?outfps=30" style="max-width:100%;border:1px solid #444;border-radius:8px" alt="live stream"></p>
        <p>Output rate:
          <select id="fps" onchange="setFps(this.value)">
            <option value="30">30 fps (default)</option>
            <option value="capture">Capture fps (no pacing)</option>
          </select>
          <span style="color:#888;font-size:0.9em">Capture fps pushes every frame the camera produces; 30 fps is smoother for browsers.</span>
        </p>
        <p>Stream: <code><a href="/stream" style="color:#6cf">/stream</a></code> ·
           Snapshot: <code><a href="/snapshot.jpg" style="color:#6cf">/snapshot.jpg</a></code></p>
        <p style="color:#888;font-size:0.9em">Use the <code>/stream</code> URL in OBS (Media Source),
        VLC (Open Network Stream), or any browser tab. Direct stream URLs:
        <code>/stream?outfps=30</code> or <code>/stream?outfps=capture</code>.</p>
        <script>
        function setFps(v) {
          var img = document.getElementById('stream');
          img.src = '/stream?outfps=' + v;
        }
        </script>
        </body></html>
        """
        sendStatus(conn, code: 200, body: html, contentType: "text/html; charset=utf-8")
    }

    private func sendMJPEGHeader(_ conn: NWConnection) {
        // NOTE: do NOT use a multiline string literal here — Swift strips the
        // final newline before the closing """, which corrupts the blank line
        // that terminates the HTTP header block (browsers/VLC then reject the
        // stream). Build with explicit \r\n escapes instead.
        let header = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: multipart/x-mixed-replace; boundary=frame\r\n"
            + "Cache-Control: no-cache\r\n"
            + "Connection: keep-alive\r\n"
            + "X-Content-Type-Options: nosniff\r\n"
            + "\r\n"
        conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in })
    }

    private func sendSnapshot(_ conn: NWConnection) {
        frameLock.lock()
        let jpeg = latestJPEG
        frameLock.unlock()
        guard let jpeg = jpeg else {
            sendStatus(conn, code: 503, body: "No frame yet", contentType: "text/plain")
            conn.cancel()
            return
        }
        var resp = Data()
        resp.append(Data("HTTP/1.1 200 OK\r\n".utf8))
        resp.append(Data("Content-Type: image/jpeg\r\n".utf8))
        resp.append(Data("Cache-Control: no-store\r\n".utf8))
        resp.append(Data("X-Content-Type-Options: nosniff\r\n".utf8))
        resp.append(Data("Content-Length: \(jpeg.count)\r\n\r\n".utf8))
        resp.append(jpeg)
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func sendStatus(_ conn: NWConnection, code: Int, body: String, contentType: String) {
        var resp = Data()
        resp.append(Data("HTTP/1.1 \(code) OK\r\n".utf8))
        resp.append(Data("Content-Type: \(contentType)\r\n".utf8))
        resp.append(Data("Cache-Control: no-store\r\n".utf8))
        resp.append(Data("X-Content-Type-Options: nosniff\r\n".utf8))
        resp.append(Data("Content-Length: \(body.utf8.count)\r\n\r\n".utf8))
        resp.append(Data(body.utf8))
        conn.send(content: resp, completion: .contentProcessed { _ in })
    }

    private func addClient(_ conn: NWConnection, outputFPS: Double?) {
        clientsLock.lock()
        clients.append(StreamClient(conn: conn, outputFPS: outputFPS ?? Self.defaultOutputFPS))
        clientsLock.unlock()
    }

    private func dropClient(_ conn: NWConnection) {
        clientsLock.lock()
        clients.removeAll { $0.conn === conn }
        clientsLock.unlock()
        conn.cancel()
    }
}
