// Minimal CMIOExtension provider test: registers a "PSEye Test" device that
// serves a color test pattern, to verify (a) plain-process providers register
// with CoreMediaIO on this macOS, and (b) they appear in AVFoundation.
// Run: swift ProviderProbe.swift  (must be inside an app bundle? we test)
import CoreMediaIO
import Foundation
import AVFoundation

final class ProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var deviceSource: DeviceSource!

    init(deviceUUID: UUID, sourceUUID: UUID) {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: nil)
        deviceSource = DeviceSource(localizedName: "PSEye Test", deviceUUID: deviceUUID, sourceUUID: sourceUUID)
        do {
            try provider.addDevice(deviceSource.device)
            print("[probe] device added")
        } catch {
            print("[probe] addDevice failed: \(error)")
        }
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}
    var availableProperties: Set<CMIOExtensionProperty> { [.providerName, .providerManufacturer] }
    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let p = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerName) { p.name = "PSEye Probe Provider" }
        if properties.contains(.providerManufacturer) { p.manufacturer = "kentwait" }
        return p
    }
    func setProviderProperties(_ p: CMIOExtensionProviderProperties) throws {}
}

final class DeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var streamSource: StreamSource!
    private var timer: DispatchSourceTimer?
    private var frameIndex: UInt64 = 0
    private var videoDescription: CMFormatDescription!
    private var bufferPool: CVPixelBufferPool!
    private let queue = DispatchQueue(label: "probe.timer", qos: .userInteractive)

    init(localizedName: String, deviceUUID: UUID, sourceUUID: UUID) {
        super.init()
        device = CMIOExtensionDevice(localizedName: localizedName, deviceID: deviceUUID, legacyDeviceID: nil, source: self)
        let dims = CMVideoDimensions(width: 640, height: 480)
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCVPixelFormatType_32BGRA,
                                       width: dims.width, height: dims.height, extensions: nil, formatDescriptionOut: &videoDescription)
        let attrs: NSDictionary = [
            kCVPixelBufferWidthKey: dims.width,
            kCVPixelBufferHeightKey: dims.height,
            kCVPixelBufferPixelFormatTypeKey: videoDescription.mediaSubType,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: CFTypeRef](),
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs, &bufferPool)
        let fmt = CMIOExtensionStreamFormat(formatDescription: videoDescription,
                                            maxFrameDuration: CMTime(value: 1, timescale: 30),
                                            minFrameDuration: CMTime(value: 1, timescale: 30),
                                            validFrameDurations: nil)
        streamSource = StreamSource(localizedName: "PSEye Test Stream", streamID: sourceUUID, streamFormat: fmt, device: device)
        do {
            try device.addStream(streamSource.stream)
            print("[probe] stream added")
        } catch {
            print("[probe] addStream failed: \(error)")
        }
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }
    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let p = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) { p.transportType = 0x76697274 /* 'virt' */ }
        if properties.contains(.deviceModel) { p.model = "PSEye Probe" }
        return p
    }
    func setDeviceProperties(_ p: CMIOExtensionDeviceProperties) throws {}

    func startStreaming() {
        print("[probe] startStreaming called")
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer!.schedule(deadline: .now(), repeating: 1.0 / 30.0)
        timer!.setEventHandler {
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, self.bufferPool, &pb)
            guard let pixelBuffer = pb else { return }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            let base = CVPixelBufferGetBaseAddress(pixelBuffer)!
            let w = CVPixelBufferGetWidth(pixelBuffer), h = CVPixelBufferGetHeight(pixelBuffer)
            let row = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            let t = Int(self.frameIndex / 2) % 256
            for y in 0..<h {
                for x in 0..<w {
                    let o = y * row + x * 4
                    ptr[o] = UInt8(x)            // B
                    ptr[o+1] = UInt8(y)          // G
                    ptr[o+2] = UInt8(t)          // R
                    ptr[o+3] = 255               // A
                }
            }
            self.frameIndex += 1
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            var timing = CMSampleTimingInfo()
            timing.presentationTimeStamp = CMClockGetTime(CMClockGetHostTimeClock())
            var sb: CMSampleBuffer!
            let err = CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                         dataReady: true, makeDataReadyCallback: nil, refcon: nil,
                                                         formatDescription: self.videoDescription, sampleTiming: &timing,
                                                         sampleBufferOut: &sb)
            if err == noErr {
                self.streamSource.stream.send(sb, discontinuity: [], hostTimeInNanoseconds: UInt64(timing.presentationTimeStamp.seconds * Double(NSEC_PER_SEC)))
            }
        }
        timer!.resume()
    }

    func stopStreaming() {
        print("[probe] stopStreaming called")
        timer?.cancel()
        timer = nil
    }
}

final class StreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let device: CMIOExtensionDevice
    private let fmt: CMIOExtensionStreamFormat
    init(localizedName: String, streamID: UUID, streamFormat: CMIOExtensionStreamFormat, device: CMIOExtensionDevice) {
        self.device = device
        self.fmt = streamFormat
        super.init()
        stream = CMIOExtensionStream(localizedName: localizedName, streamID: streamID, direction: .source, clockType: .hostTime, source: self)
    }
    var formats: [CMIOExtensionStreamFormat] { [fmt] }
    var activeFormatIndex: Int = 0
    var availableProperties: Set<CMIOExtensionProperty> { [.streamActiveFormatIndex, .streamFrameDuration] }
    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let p = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { p.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { p.frameDuration = CMTime(value: 1, timescale: 30) }
        return p
    }
    func setStreamProperties(_ p: CMIOExtensionStreamProperties) throws {}
    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool { true }
    func startStream() throws {
        (device.source as? DeviceSource)?.startStreaming()
    }
    func stopStream() throws {
        (device.source as? DeviceSource)?.stopStreaming()
    }
}

// --- main ---
let deviceUUID = UUID(uuidString: "8E1B2A3C-4D5E-4F60-9A7B-8C9D0E1F2A3B")!
let sourceUUID = UUID(uuidString: "1A2B3C4D-5E6F-4A7B-8C9D-0E1F2A3B4C5D")!
print("[probe] starting provider service...")
let src = ProviderSource(deviceUUID: deviceUUID, sourceUUID: sourceUUID)
CMIOExtensionProvider.startService(provider: src.provider)
print("[probe] startService returned; running runloop")

// Self-check: enumerate AVCaptureDevices after a delay
DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
    let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera],
                                                     mediaType: .video, position: .unspecified)
    print("[probe] AVFoundation sees: \(discovery.devices.map { $0.localizedName })")
    exit(0)
}

RunLoop.main.run()
