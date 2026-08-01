//
//  PSEyeDeviceSource.swift
//  Owns the PS3 Eye camera (via the C shim), the pixel buffer pool, and the
//  capture thread. On startStreaming it opens the camera and pushes frames as
//  CMSampleBuffers into the stream. Modeled on OBS's OBSCameraDeviceSource.
//
import CoreMediaIO
import Foundation
import os.log

// Formats advertised to apps. Order matters: index 0 is the default.
enum PSEyeMode {
    static let formats: [(w: Int32, h: Int32, fps: Int32)] = [
        (640, 480, 60),   // VGA
        (320, 240, 125),  // QVGA high-speed
    ]
}

class PSEyeDeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var streamSource: PSEyeStreamSource!

    // camera (C shim)
    private var camera: OpaquePointer?
    private var captureThread: Thread?
    private var stopRequested = false
    private var captureLock = NSLock()
    private var activeModeIndex = 0

    // pixel buffers
    private var videoDescription: CMFormatDescription!
    private var bufferPool: CVPixelBufferPool!
    private var bufferAuxAttributes: NSDictionary!

    private let captureQueue = DispatchQueue(label: "pseye.capture", qos: .userInteractive)

    init(localizedName: String, deviceUUID: UUID, sourceUUID: UUID) {
        super.init()
        device = CMIOExtensionDevice(
            localizedName: localizedName,
            deviceID: deviceUUID,
            legacyDeviceID: nil,
            source: self)

        let mode = PSEyeMode.formats[0]
        let dimensions = CMVideoDimensions(width: mode.w, height: mode.h)
        CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCVPixelFormatType_32BGRA,
            width: dimensions.width,
            height: dimensions.height,
            extensions: nil,
            formatDescriptionOut: &videoDescription)

        let pixelBufferAttributes: NSDictionary = [
            kCVPixelBufferWidthKey: dimensions.width,
            kCVPixelBufferHeightKey: dimensions.height,
            kCVPixelBufferPixelFormatTypeKey: videoDescription.mediaSubType,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: CFTypeRef](),
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, pixelBufferAttributes, &bufferPool)
        bufferAuxAttributes = [kCVPixelBufferPoolAllocationThresholdKey: 5]

        let streamFormat = CMIOExtensionStreamFormat(
            formatDescription: videoDescription,
            maxFrameDuration: CMTime(value: 1, timescale: mode.fps),
            minFrameDuration: CMTime(value: 1, timescale: mode.fps),
            validFrameDurations: nil)

        streamSource = PSEyeStreamSource(
            localizedName: "PS3 Eye Stream",
            streamID: sourceUUID,
            streamFormat: streamFormat,
            device: device)

        do {
            try device.addStream(streamSource.stream)
        } catch {
            os_log("failed to add stream: %@", log: log, type: .fault, error.localizedDescription)
            fatalError("Failed to add stream: \(error.localizedDescription)")
        }
    }

    // MARK: - Device properties

    var availableProperties: Set<CMIOExtensionProperty> {
        return [.deviceTransportType, .deviceModel]
    }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws
        -> CMIOExtensionDeviceProperties
    {
        let deviceProperties = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) {
            deviceProperties.transportType = 0x75736220 // 'usb '
        }
        if properties.contains(.deviceModel) {
            deviceProperties.model = "SLEH-00330"
        }
        return deviceProperties
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {
    }

    // MARK: - Streaming

    func startStreaming() {
        captureLock.lock()
        defer { captureLock.unlock() }

        guard camera == nil else { return } // already running
        stopRequested = false

        let mode = PSEyeMode.formats[activeModeIndex]
        os_log("startStreaming mode %dx%d@%d", log: log, type: .info, mode.w, mode.h, mode.fps)

        // Open the camera. This performs USB register writes (~100ms).
        let count = pseye_count()
        guard count > 0 else {
            os_log("no PS3 Eye camera found (count=%d)", log: log, type: .error, count)
            return
        }
        guard let cam = pseye_open(0) else {
            os_log("pseye_open failed", log: log, type: .error)
            return
        }
        guard pseye_init(cam, UInt32(mode.w), UInt32(mode.h), UInt16(mode.fps)) else {
            os_log("pseye_init failed", log: log, type: .error)
            pseye_close(cam)
            return
        }
        let actualW = pseye_width(cam)
        let actualH = pseye_height(cam)
        let actualFps = pseye_fps(cam)
        os_log("camera opened %dx%d@%d", log: log, type: .info, actualW, actualH, actualFps)

        guard pseye_start(cam) else {
            os_log("pseye_start failed", log: log, type: .error)
            pseye_close(cam)
            return
        }
        camera = cam

        captureThread = Thread { [weak self] in
            self?.captureLoop()
        }
        captureThread?.name = "PSEyeCapture"
        captureThread?.start()
    }

    func stopStreaming() {
        captureLock.lock()
        stopRequested = true
        if let cam = camera {
            pseye_stop(cam)   // aborts the frame queue, wakes the capture thread
            pseye_close(cam)
            camera = nil
        }
        captureLock.unlock()

        captureThread?.cancel()
        captureThread = nil
        os_log("stopStreaming done", log: log, type: .info)
    }

    private func captureLoop() {
        // Buffers sized for the largest advertised mode (640x480x3)
        let maxBytes = 640 * 480 * 3
        var rgb = [UInt8](repeating: 0, count: maxBytes)
        var frameCount: UInt64 = 0

        while true {
            if stopRequested { break }

            guard let cam = camera else { break }

            // Block up to 250ms for a frame; returns false on stop.
            let ok = pseye_grab_rgb(cam, &rgb, 250)
            if !ok { continue }
            if stopRequested { break }

            frameCount += 1
            sendFrame(rgb: rgb, count: frameCount)
        }
        os_log("capture thread exiting (frames=%llu)", log: log, type: .info, frameCount)
    }

    private func sendFrame(rgb: [UInt8], count: UInt64) {
        guard let cam = camera else { return }
        let w = Int(pseye_width(cam))
        let h = Int(pseye_height(cam))

        var error: CVReturn = noErr
        var pixelBuffer: CVPixelBuffer?
        error = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, bufferPool, bufferAuxAttributes, &pixelBuffer)
        if error == kCVReturnPoolAllocationFailed {
            os_log("pixel buffer pool exhausted; dropping frame", log: log, type: .error)
            return
        }
        guard error == noErr, let pixelBuffer = pixelBuffer else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let dest = CVPixelBufferGetBaseAddress(pixelBuffer)!
            .assumingMemoryBound(to: UInt8.self)
        let destRowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)

        // ps3eye gives RGB; CMIO format is 32BGRA. Swap R<->B, add alpha.
        if destRowBytes == w * 4 {
            for i in 0..<(w * h) {
                let r = rgb[i * 3]
                let g = rgb[i * 3 + 1]
                let b = rgb[i * 3 + 2]
                dest[i * 4] = b
                dest[i * 4 + 1] = g
                dest[i * 4 + 2] = r
                dest[i * 4 + 3] = 255
            }
        } else {
            for y in 0..<h {
                let rowDest = dest + y * destRowBytes
                for x in 0..<w {
                    let src = (y * w + x) * 3
                    let r = rgb[src], g = rgb[src + 1], b = rgb[src + 2]
                    rowDest[x * 4] = b
                    rowDest[x * 4 + 1] = g
                    rowDest[x * 4 + 2] = r
                    rowDest[x * 4 + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var timingInfo = CMSampleTimingInfo()
        timingInfo.presentationTimeStamp = CMClockGetTime(CMClockGetHostTimeClock())
        timingInfo.duration = CMTime(value: 1, timescale: CMTimeScale(pseye_fps(cam)))

        var sampleBuffer: CMSampleBuffer!
        error = CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: videoDescription,
            sampleTiming: &timingInfo,
            sampleBufferOut: &sampleBuffer)

        if error == noErr {
            streamSource.stream.send(
                sampleBuffer,
                discontinuity: [],
                hostTimeInNanoseconds: UInt64(
                    timingInfo.presentationTimeStamp.seconds * Double(NSEC_PER_SEC)))
        }
    }

    // MARK: - Format switching

    func setActiveFormatIndex(_ index: Int) {
        guard index >= 0 && index < PSEyeMode.formats.count else { return }
        guard index != activeModeIndex else { return }
        os_log("switching format to index %d", log: log, type: .info, index)

        let wasStreaming = (camera != nil)
        if wasStreaming {
            stopStreaming()
        }
        activeModeIndex = index
        if wasStreaming {
            startStreaming()
        }
    }
}
