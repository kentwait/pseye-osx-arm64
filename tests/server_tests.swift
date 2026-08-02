// server_tests.swift — test harness for PSEyeServer.
//
// Compiles against the REAL server code (PSEyeServer.swift) but links the
// stub camera (stub_camera.c) instead of real hardware, so the whole HTTP
// surface can be exercised deterministically: no camera, no libusb needed.
//
// Usage: ./tests/run_tests.sh

import Foundation
import Network
import ImageIO
import UniformTypeIdentifiers

// C stub accessors (defined in stub_camera.c)
@_silgen_name("pseye_test_open_count")  func test_open_count() -> Int32
@_silgen_name("pseye_test_stop_count")  func test_stop_count() -> Int32
@_silgen_name("pseye_test_close_count") func test_close_count() -> Int32
@_silgen_name("pseye_test_led")         func test_led() -> Int32
@_silgen_name("pseye_test_grabbed")     func test_grabbed() -> Int32
@_silgen_name("pseye_test_init_w")      func test_init_w() -> UInt32
@_silgen_name("pseye_test_init_h")      func test_init_h() -> UInt32
@_silgen_name("pseye_test_init_fps")    func test_init_fps() -> UInt32
@_silgen_name("pseye_test_reset")       func test_reset()
@_silgen_name("pseye_test_set_grab_returns") func test_set_grab_returns(_ v: Int32)
@_silgen_name("pseye_test_set_open_succeeds") func test_set_open_succeeds(_ v: Int32)

// MARK: - Tiny test framework

private var failures = 0
private var passes = 0

func check(_ name: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passes += 1
        print("  ok \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    } else {
        failures += 1
        print("  FAIL \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

func section(_ title: String) { print("\n== \(title) ==") }

// MARK: - HTTP helpers

struct HTTPResponse {
    let status: Int
    let headers: [String: String]
    let body: Data
}

/// One-shot GET with full control over request headers.
/// Reads the whole response (body up to maxBytes). Returns nil on any
/// transport failure (connection refused, reset, timeout).
func httpGet(_ port: UInt16, path: String, extraHeaders: [String] = [], maxBody: Int = 2 << 20) -> HTTPResponse? {
    let sem = DispatchSemaphore(value: 0)
    var result: HTTPResponse?

    let params = NWParameters.tcp
    params.allowLocalEndpointReuse = true
    let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: params)

    var headers = ["Host: localhost", "Connection: close"]
    headers.append(contentsOf: extraHeaders)
    let request = "GET \(path) HTTP/1.1\r\n" + headers.joined(separator: "\r\n") + "\r\n\r\n"

    var received = Data()
    var statusLine = ""
    var headersDict: [String: String] = [:]
    var headerParsed = false

    func parseHeader() {
        guard !headerParsed, let range = received.range(of: Data("\r\n\r\n".utf8)) else { return }
        let headerBytes = Data(received[..<range.lowerBound])
        let headerStr = String(data: headerBytes, encoding: .utf8) ?? ""
        let lines = headerStr.components(separatedBy: "\r\n")
        statusLine = lines.first ?? ""
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1).map(String.init)
            if kv.count == 2 { headersDict[kv[0].lowercased()] = kv[1].trimmingCharacters(in: .whitespaces) }
        }
        received = Data(received[range.upperBound...])
        headerParsed = true
    }

    func finish() {
        let status = Int(statusLine.split(separator: " ").dropFirst().first ?? "") ?? 0
        result = HTTPResponse(status: status, headers: headersDict, body: received.prefix(maxBody))
        sem.signal()
    }

    func receiveLoop() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data = data { received.append(data) }
            parseHeader()
            if received.count >= maxBody || isComplete || error != nil {
                finish()
            } else {
                receiveLoop()
            }
        }
    }

    conn.stateUpdateHandler = { state in
        if case .ready = state {
            conn.send(content: Data(request.utf8), completion: .contentProcessed { _ in receiveLoop() })
        } else if case .failed = state {
            sem.signal()
        }
    }
    conn.start(queue: DispatchQueue(label: "test-http"))
    _ = sem.wait(timeout: .now() + 10)
    conn.cancel()
    return result
}

/// Open a stream connection, send a GET, and collect bytes for `duration`
/// seconds. Returns the raw accumulated bytes (for multipart frame counting).
func httpStreamBytes(_ port: UInt16, path: String, duration: Double) -> Data {
    let sem = DispatchSemaphore(value: 0)
    var collected = Data()

    let params = NWParameters.tcp
    params.allowLocalEndpointReuse = true
    let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: params)

    let request = "GET \(path) HTTP/1.1\r\nHost: localhost\r\nAccept: image/*\r\nConnection: keep-alive\r\n\r\n"

    conn.stateUpdateHandler = { state in
        if case .ready = state {
            conn.send(content: Data(request.utf8), completion: .contentProcessed { _ in
                loop() // start collecting; run until the duration expires
                DispatchQueue.global().asyncAfter(deadline: .now() + duration) {
                    sem.signal()
                }
            })
        }
    }
    func loop() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data = data { collected.append(data) }
            if isComplete || error != nil { sem.signal(); return }
            loop()
        }
    }
    conn.start(queue: DispatchQueue(label: "test-stream"))
    _ = sem.wait(timeout: .now() + duration + 10)
    conn.cancel()
    return collected
}

// MARK: - JPEG helpers

/// Decode JPEG data; return (width, height, leftPixelBrightness, rightPixelBrightness)
/// Brightness is average of the left/right half luminance, 0...255.
func jpegHalves(_ data: Data) -> (w: Int, h: Int, left: Double, right: Double)? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let w = img.width, h = img.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let data = ctx.data else { return nil }
    let ptr = data.assumingMemoryBound(to: UInt8.self)
    var leftSum = 0.0, rightSum = 0.0
    var leftCount = 0, rightCount = 0
    for y in 0..<h {
        for x in 0..<w {
            let i = (y * w + x) * 4
            let lum = 0.299 * Double(ptr[i]) + 0.587 * Double(ptr[i+1]) + 0.114 * Double(ptr[i+2])
            if x < w / 2 { leftSum += lum; leftCount += 1 } else { rightSum += lum; rightCount += 1 }
        }
    }
    return (w, h, leftSum / Double(leftCount), rightSum / Double(rightCount))
}

/// Count occurrences of `sep` in `data`.
func countOccurrences(_ data: Data, of sep: Data) -> Int {
    guard sep.count > 0, data.count >= sep.count else { return 0 }
    var count = 0
    var i = 0
    while i <= data.count - sep.count {
        if data.subdata(in: i..<(i + sep.count)) == sep {
            count += 1
            i += sep.count
        } else {
            i += 1
        }
    }
    return count
}

// MARK: - Unit tests

func testModeMetadata() {
    section("unit: PSEyeMode metadata")
    check("vga60 = 640x480@60", PSEyeMode.vga60.w == 640 && PSEyeMode.vga60.h == 480 && PSEyeMode.vga60.fps == 60,
          "\(PSEyeMode.vga60.label)")
    check("vga30 = 640x480@30", PSEyeMode.vga30.w == 640 && PSEyeMode.vga30.h == 480 && PSEyeMode.vga30.fps == 30,
          "\(PSEyeMode.vga30.label)")
    check("qvga125 = 320x240@125", PSEyeMode.qvga125.w == 320 && PSEyeMode.qvga125.h == 240 && PSEyeMode.qvga125.fps == 125,
          "\(PSEyeMode.qvga125.label)")
    check("qvga60 = 320x240@60", PSEyeMode.qvga60.w == 320 && PSEyeMode.qvga60.h == 240 && PSEyeMode.qvga60.fps == 60,
          "\(PSEyeMode.qvga60.label)")
    check("qvga30 = 320x240@30", PSEyeMode.qvga30.w == 320 && PSEyeMode.qvga30.h == 240 && PSEyeMode.qvga30.fps == 30,
          "\(PSEyeMode.qvga30.label)")
    check("labels unique", Set(PSEyeMode.allCases.map(\.label)).count == PSEyeMode.allCases.count)
    check("menuOrder covers all modes", Set(PSEyeMode.menuOrder) == Set(PSEyeMode.allCases))
}

func testFlippedJPEG() {
    section("unit: flippedJPEG mirror correctness")
    // Build a synthetic 4x2 grayscale JPEG: [255,255,0,0] (white left, black right)
    let w = 4, h = 2
    var pixels = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h { for x in 0..<(w/2) { pixels[y*w + x] = 255 } }
    guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8,
                              bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let img = ctx.makeImage() else { check("synthetic image build", false); return }
    let srcData = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(srcData, UTType.jpeg.identifier as CFString, 1, nil) else {
        check("synthetic jpeg dest", false); return
    }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { check("synthetic jpeg finalize", false); return }
    let jpeg = srcData as Data

    let server = PSEyeServer()
    guard let flippedData = server.flippedJPEG(jpeg) else { check("flippedJPEG returns data", false); return }
    check("flippedJPEG returns data", true)

    // decode flipped and compare halves
    guard let fsrc = CGImageSourceCreateWithData(flippedData as CFData, nil),
          let fimg = CGImageSourceCreateImageAtIndex(fsrc, 0, nil) else {
        check("flipped decodes", false); return
    }
    check("flipped decodes", true)
    guard let fctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                               bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
    fctx.draw(fimg, in: CGRect(x: 0, y: 0, width: w, height: h))
    let fdata = fctx.data!.assumingMemoryBound(to: UInt8.self)
    let left = (0..<(w/2)).map { Int(fdata[$0]) }.reduce(0, +)
    let right = ((w/2)..<w).map { Int(fdata[$0]) }.reduce(0, +)
    // left should be ~0 (black), right ~255*2 (white)
    check("flipped: left half dark", left < 40, "left=\(left)")
    check("flipped: right half light", right > 400, "right=\(right)")
}

// MARK: - Integration tests

let testPort: UInt16 = 18765

func withServer(_ body: (PSEyeServer) -> Void) {
    let server = PSEyeServer()
    server.port = testPort
    server.mode = .vga60
    test_reset()
    guard server.start() else {
        check("server start", false, "start() returned false")
        return
    }
    // wait for listener ready
    Thread.sleep(forTimeInterval: 0.5)
    body(server)
    if server.running { server.stop() }
    Thread.sleep(forTimeInterval: 0.3)
}

func testEndpoints() {
    section("integration: HTTP endpoints (stub camera)")
    withServer { server in
        // status.json
        if let r = httpGet(testPort, path: "/status.json") {
            check("status.json HTTP 200", r.status == 200, "status=\(r.status)")
            if let json = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] {
                check("status.json running", json["running"] as? Bool == true)
                check("status.json mode", json["mode"] as? String == "640×480 @ 60 fps", "\(json["mode"] ?? "nil")")
                check("status.json w/h", json["w"] as? Int == 640 && json["h"] as? Int == 480)
                check("status.json captureFPS", json["captureFPS"] as? Double == 60.0)
                check("status.json epoch starts at 1", json["epoch"] as? Int == 1)
                check("status.json hasFrame", json["hasFrame"] as? Bool == true)
                check("status.json generation > 0", (json["generation"] as? Int ?? 0) > 0)
            } else {
                check("status.json parses", false)
            }
        } else {
            check("status.json reachable", false)
        }

        // root page
        if let r = httpGet(testPort, path: "/") {
            check("GET / 200 + html", r.status == 200 && (r.headers["content-type"] ?? "").contains("text/html"))
            let html = String(data: r.body, encoding: .utf8) ?? ""
            check("page has stream img", html.contains("id=\"stream\""))
            check("page has toggles", html.contains("btnFill") && html.contains("btnFlip") && html.contains("btnStats"))
            check("page has stats panel", html.contains("statsPanel"))
            check("page has snapshot link", html.contains("snapLink"))
            check("page has footer", html.contains("footer") && html.contains("GPL-2.0"))
            check("page title", html.contains("PS3 Eye Camera"))
        } else {
            check("GET / reachable", false)
        }

        // 404
        if let r = httpGet(testPort, path: "/nope") {
            check("GET /nope 404", r.status == 404, "status=\(r.status) body=\(String(data: r.body, encoding: .utf8) ?? "")")
        } else {
            check("GET /nope reachable", false)
        }
    }
}

func testSnapshotAndFlip() {
    section("integration: snapshot + flip")
    withServer { server in
        // plain snapshot
        guard let r = httpGet(testPort, path: "/snapshot.jpg") else {
            check("snapshot reachable", false); return
        }
        check("snapshot HTTP 200", r.status == 200)
        check("snapshot content-type image/jpeg", (r.headers["content-type"] ?? "").contains("image/jpeg"))
        let cd = r.headers["content-disposition"] ?? ""
        check("snapshot Content-Disposition filename format",
              cd.range(of: #"attachment; filename="[0-9]{8}_[0-9]{6}_640_60\.jpg""#, options: .regularExpression) != nil,
              cd)
        if let halves = jpegHalves(r.body) {
            check("snapshot is 640x480 jpeg", halves.w == 640 && halves.h == 480, "\(halves.w)x\(halves.h)")
            check("snapshot left dark (camera frame)", halves.left < 60, "left=\(halves.left)")
            check("snapshot right light (camera frame)", halves.right > 190, "right=\(halves.right)")
        } else {
            check("snapshot decodes as jpeg", false)
        }

        // flipped snapshot
        guard let rf = httpGet(testPort, path: "/snapshot.jpg?flip=1") else {
            check("flipped snapshot reachable", false); return
        }
        check("flipped snapshot HTTP 200", rf.status == 200)
        let cdf = rf.headers["content-disposition"] ?? ""
        check("flipped snapshot filename format",
              cdf.range(of: #"attachment; filename="[0-9]{8}_[0-9]{6}_640_60\.jpg""#, options: .regularExpression) != nil,
              cdf)
        if let halves = jpegHalves(rf.body) {
            check("flipped snapshot is 640x480 jpeg", halves.w == 640 && halves.h == 480)
            check("flipped: left now light", halves.left > 190, "left=\(halves.left)")
            check("flipped: right now dark", halves.right < 60, "right=\(halves.right)")
        } else {
            check("flipped snapshot decodes as jpeg", false)
        }

        // Alias route /snapshot (no extension) behaves like /snapshot.jpg
        guard let ra = httpGet(testPort, path: "/snapshot") else {
            check("snapshot alias reachable", false); return
        }
        check("snapshot alias HTTP 200", ra.status == 200)
        check("snapshot alias content-type image/jpeg", (ra.headers["content-type"] ?? "").contains("image/jpeg"))
        if let halves = jpegHalves(ra.body) {
            check("snapshot alias unflipped (left dark)", halves.left < 60, "left=\(halves.left)")
        } else {
            check("snapshot alias decodes as jpeg", false)
        }

        // flip=true spelling (the route accepts both 1 and true)
        guard let rt = httpGet(testPort, path: "/snapshot.jpg?flip=true") else {
            check("flip=true reachable", false); return
        }
        check("flip=true HTTP 200", rt.status == 200)
        if let halves = jpegHalves(rt.body) {
            check("flip=true mirrors (left light)", halves.left > 190, "left=\(halves.left)")
        } else {
            check("flip=true decodes as jpeg", false)
        }

        // flip=0 explicitly off -> unflipped
        guard let r0 = httpGet(testPort, path: "/snapshot.jpg?flip=0") else {
            check("flip=0 reachable", false); return
        }
        check("flip=0 HTTP 200", r0.status == 200)
        if let halves = jpegHalves(r0.body) {
            check("flip=0 unflipped (left dark)", halves.left < 60, "left=\(halves.left)")
        } else {
            check("flip=0 decodes as jpeg", false)
        }
    }
}

func testStream() {
    section("integration: /stream (Accept routing, multipart, pacing)")
    withServer { server in
        // Browser navigation (Accept: text/html) gets the HTML page
        if let r = httpGet(testPort, path: "/stream", extraHeaders: ["Accept: text/html"]) {
            check("stream Accept:text/html -> HTML page", r.status == 200 && (r.headers["content-type"] ?? "").contains("text/html"))
        } else {
            check("stream html reachable", false)
        }

        // Pacing assertions must survive BOTH a 60 Hz local timer and the
        // ~30 Hz timer granularity of macOS CI VMs (frame counts come out
        // roughly halved there), so they check floors and the relative
        // invariants of the token bucket, not absolute rates.
        let dur = 3.0
        let bytes = httpStreamBytes(testPort, path: "/stream?outfps=capture", duration: dur)
        let frames = countOccurrences(bytes, of: Data("--frame\r\n".utf8))
        check("stream capture rate delivers frames (>30 in 3s)", frames > 30, "frames=\(frames)")

        let bytes30 = httpStreamBytes(testPort, path: "/stream?outfps=30", duration: dur)
        let frames30 = countOccurrences(bytes30, of: Data("--frame\r\n".utf8))
        check("stream 30fps cap delivers frames (>15 in 3s)", frames30 > 15, "frames=\(frames30)")
        check("stream 30fps cap never exceeds capture rate", frames30 <= frames + 10, "cap=\(frames30) capture=\(frames)")

        let bytes60 = httpStreamBytes(testPort, path: "/stream?outfps=60", duration: dur)
        let frames60 = countOccurrences(bytes60, of: Data("--frame\r\n".utf8))
        check("stream outfps=60 delivers at least the 30fps cap", frames60 >= frames30, "60=\(frames60) 30=\(frames30)")

        let bytesBad = httpStreamBytes(testPort, path: "/stream?outfps=abc", duration: dur)
        let framesBad = countOccurrences(bytesBad, of: Data("--frame\r\n".utf8))
        check("stream invalid outfps matches capture rate",
              abs(framesBad - frames) <= max(10, frames / 2), "bad=\(framesBad) capture=\(frames)")
    }
}

func testConnectionClose() {
    section("integration: Connection: close (one-shot responses)")
    withServer { server in
        // Replicate the Safari bug: load "/" then the <img> requests
        // /stream on the SAME connection. The server reads exactly one
        // request per connection, so after the first response the
        // connection must be closed — the second request gets EOF, not
        // a response. (Before the fix: keep-alive advertised + one-shot
        // read = second request hangs forever = blank first load.)
        let sem = DispatchSemaphore(value: 0)
        var outcome = "no result"
        var responses = 0
        var sawResponse = false
        var sawEOF = false

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: testPort)!, using: params)

        // Request #1: the page. Request #2 (on the same connection): the stream.
        let request = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
            + "GET /stream HTTP/1.1\r\nHost: localhost\r\nAccept: image/*\r\n\r\n"

        conn.stateUpdateHandler = { state in
            if case .ready = state {
                conn.send(content: Data(request.utf8), completion: .contentProcessed { _ in loop() })
            } else if case .failed = state {
                sem.signal()
            }
        }

        func loop() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let data = data, data.count > 0 {
                    // count completed responses (headers fully received)
                    var s = String(data: data, encoding: .utf8) ?? ""
                    while let r = s.range(of: "\r\n\r\n") {
                        responses += 1
                        s = String(s[r.upperBound...])
                    }
                    sawResponse = true
                }
                if isComplete || error != nil {
                    sawEOF = true
                    sem.signal()
                    return
                }
                loop()
            }
        }

        conn.start(queue: DispatchQueue(label: "test-connclose"))
        _ = sem.wait(timeout: .now() + 8)
        conn.cancel()

        // Expected: exactly ONE response (the page), then the server closes
        // the connection before the second request can be answered.
        let good = responses == 1 && sawResponse && sawEOF
        check("one-shot responses close the connection (1 response then EOF)",
              good, "responses=\(responses) eof=\(sawEOF)")
    }
}

func testRestartAndStop() {
    section("integration: restart keeps listener, stop cleans up camera")
    let server = PSEyeServer()
    server.port = testPort
    test_reset()
    guard server.start() else { check("server start", false); return }
    Thread.sleep(forTimeInterval: 0.5)

    check("stub: camera opened", test_open_count() == 1, "open=\(test_open_count())")
    check("stub: init called with 640x480@60", test_init_w() == 640 && test_init_h() == 480 && test_init_fps() == 60)
    check("stub: frames grabbed", test_grabbed() == 1)
    check("stub: LED on while streaming", test_led() == 1)

    // epoch 1 on first start
    if let r = httpGet(testPort, path: "/status.json"),
       let json = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] {
        check("epoch 1 on first start", json["epoch"] as? Int == 1)
    }

    // restart: listener must stay up (status.json responds DURING restart)
    server.mode = .qvga125
    let restarted = server.restart()
    check("restart() returns true", restarted)
    Thread.sleep(forTimeInterval: 0.5)
    if let r = httpGet(testPort, path: "/status.json"),
       let json = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] {
        check("status.json reachable after restart (listener survived)", r.status == 200)
        check("epoch bumped to 2", json["epoch"] as? Int == 2)
        check("mode switched to qvga125", json["mode"] as? String == "320×240 @ 125 fps")
        check("w/h now 320x240", json["w"] as? Int == 320 && json["h"] as? Int == 240)
        check("stub re-inited at 320x240@125", test_init_w() == 320 && test_init_h() == 240 && test_init_fps() == 125)
    } else {
        check("status.json after restart", false)
    }

    // stop: camera must be stopped (pseye_stop -> LED off) and port closed
    server.stop()
    Thread.sleep(forTimeInterval: 0.3)
    check("stub: pseye_stop called", test_stop_count() >= 1, "stop_count=\(test_stop_count())")
    check("stub: LED off after stop", test_led() == 0)
    check("server no longer running", server.running == false)
    let afterStop = httpGet(testPort, path: "/status.json")
    check("port closed after stop", afterStop == nil || afterStop?.status == 0)
}

func testNoFrameStartup() {
    section("integration: camera that never delivers a frame (start must fail cleanly)")
    let server = PSEyeServer()
    server.port = testPort
    test_reset()
    test_set_grab_returns(0) // simulate dead camera: grab always fails
    let started = server.start()
    check("start() returns false when no frames within 3s", started == false)
    // the capture thread must be joined + camera closed cleanly (no leak,
    // no SIGABRT from racing pseye_stop against a live libusb grab)
    check("camera closed after failed start", test_close_count() >= 1, "close=\(test_close_count())")
    check("camera stopped after failed start", test_stop_count() >= 1, "stop=\(test_stop_count())")
    check("server not running", server.running == false)
    // and it must be able to start fresh afterwards (stub back to healthy)
    test_set_grab_returns(1)
    let second = server.start()
    check("start() works again after recovery", second == true)
    if server.running { server.stop() }
    Thread.sleep(forTimeInterval: 0.3)
}

func testRestartFailure() {
    section("integration: restart with camera unplugged (fallback to stopped)")
    let server = PSEyeServer()
    server.port = testPort
    test_reset()
    guard server.start() else { check("server start", false); return }
    Thread.sleep(forTimeInterval: 0.5)
    check("running before unplug", server.running == true)

    // Simulate the camera being unplugged: next pseye_open fails.
    test_set_open_succeeds(0)
    let restarted = server.restart()
    check("restart() returns false when camera gone", restarted == false)
    check("server marked stopped after failed restart", server.running == false)

    // The listener must survive (page shows 'stopped', not connection-refused).
    Thread.sleep(forTimeInterval: 0.3)
    if let r = httpGet(testPort, path: "/status.json"),
       let json = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] {
        check("status.json still reachable after failed restart", r.status == 200)
        check("status.json reports running:false", json["running"] as? Bool == false)
    } else {
        check("status.json after failed restart", false)
    }

    // Recovery: camera re-plugged, start works again. The listener from the
    // failed restart must be REUSED (no "Address already in use" second bind).
    test_set_open_succeeds(1)
    let second = server.start()
    check("start() works after re-plug", second == true)
    Thread.sleep(forTimeInterval: 0.3)
    if let r = httpGet(testPort, path: "/status.json"),
       let json = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] {
        check("server serving again after re-plug (listener reused)", r.status == 200 && (json["running"] as? Bool == true))
    } else {
        check("server serving again after re-plug", false)
    }
    if server.running { server.stop() }
    Thread.sleep(forTimeInterval: 0.3)
}

// MARK: - Main

@main
struct TestRunner {
    static func main() {
        print("PSEyeServer test suite (stub camera, no hardware)")
        print("===================================================")
        testModeMetadata()
        testFlippedJPEG()
        testEndpoints()
        testSnapshotAndFlip()
        testStream()
        testConnectionClose()
        testRestartAndStop()
        testNoFrameStartup()
        testRestartFailure()
        print("\n===================================================")
        print("\(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
