// ProviderProbe v2 — tests whether an APP-HOSTED CMIOExtensionProvider
// (no system extension) registers with CoreMediaIO. Keeps running; the
// AVFoundation enumeration happens 5s after start so registration settles.
import AVFoundation
import CoreMediaIO
import CoreVideo
import Foundation
import os.log

let log = OSLog(subsystem: "io.github.kentwait.pseye.providerprobe", category: "probe")
func report(_ msg: String) {
    os_log("%{public}@", log: log, type: .info, msg)
    print(msg)
}

class ProbeDeviceSource: NSObject, CMIOExtensionDeviceSource {
    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        return CMIOExtensionDeviceProperties(dictionary: [:])
    }
    func setDeviceProperties(_ p: CMIOExtensionDeviceProperties) throws {}
    var availableProperties: Set<CMIOExtensionProperty> { [] }
}

class ProbeStreamSource: NSObject, CMIOExtensionStreamSource {
    var formats: [CMIOExtensionStreamFormat] { [] }
    var availableProperties: Set<CMIOExtensionProperty> { [] }
    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        CMIOExtensionStreamProperties(dictionary: [:])
    }
    func setStreamProperties(_ p: CMIOExtensionStreamProperties) throws {}
    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool { true }
    func startStream() throws { report("stream start requested") }
    func stopStream() throws { report("stream stop requested") }
}

class ProbeProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var device: CMIOExtensionDevice!
    private var stream: CMIOExtensionStream!

    static let deviceUUID = UUID(uuidString: "ed80b598-5603-4ab8-a087-759760dcb3ab")!
    static let sourceUUID = UUID(uuidString: "9353b6a7-0132-4619-9fd0-47f8768eb214")!

    override init() {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: nil)

        var desc: CMFormatDescription!
        let dims = CMVideoDimensions(width: 640, height: 480)
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
            codecType: kCVPixelFormatType_32BGRA, width: dims.width, height: dims.height,
            extensions: nil, formatDescriptionOut: &desc)
        let fmt = CMIOExtensionStreamFormat(
            formatDescription: desc,
            maxFrameDuration: CMTime(value: 1, timescale: 60),
            minFrameDuration: CMTime(value: 1, timescale: 60),
            validFrameDurations: nil)

        let deviceSource = ProbeDeviceSource()
        let streamSource = ProbeStreamSource()
        device = CMIOExtensionDevice(localizedName: "PS3 Eye (probe)",
            deviceID: Self.deviceUUID, legacyDeviceID: nil, source: deviceSource)
        stream = CMIOExtensionStream(localizedName: "PS3 Eye Stream",
            streamID: Self.sourceUUID, direction: .source, clockType: .hostTime, source: streamSource)
        try! device.addStream(stream)
        try! provider.addDevice(device)
        report("provider+device+stream created")
    }

    func connect(to client: CMIOExtensionClient) throws { report("client connected") }
    func disconnect(from client: CMIOExtensionClient) { report("client disconnected") }

    var availableProperties: Set<CMIOExtensionProperty> { [.providerName] }
    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let p = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerName) { p.name = "PS3 Eye Probe" }
        return p
    }
    func setProviderProperties(_ p: CMIOExtensionProviderProperties) throws {}
}

report("=== ProviderProbe v2 (app-hosted provider test) ===")
report("euid=\(geteuid())")

let source = ProbeProviderSource()
CMIOExtensionProvider.startService(provider: source.provider)
report("startService returned")

// Enumerate after registration settles
DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
    report("--- AVFoundation enumeration ---")
    var out = "AVFoundation enumeration at \(Date()):\n"
    let devices = AVCaptureDevice.devices(for: .video)
    out += "AVCaptureDevice count: \(devices.count)\n"
    for d in devices {
        out += "  device: \(d.localizedName) uid=\(d.uniqueID)\n"
    }
    let discovery = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.external, .builtInWideAngleCamera],
        mediaType: .video, position: .unspecified)
    out += "DiscoverySession count: \(discovery.devices.count)\n"
    for d in discovery.devices {
        out += "  found: \(d.localizedName)\n"
    }
    out += "--- done ---\n"
    print(out)
    try? out.write(toFile: "/tmp/providerprobe2_result.txt", atomically: true, encoding: .utf8)
}

dispatchMain()
