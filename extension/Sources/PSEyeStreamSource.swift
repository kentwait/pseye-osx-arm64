//
//  PSEyeStreamSource.swift
//  Exposes the stream (formats, frame duration) and forwards start/stop
//  to the device source. Modeled on OBS's OBSCameraStreamSource.
//
import CoreMediaIO
import Foundation
import os.log

class PSEyeStreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let device: CMIOExtensionDevice
    private let streamFormat: CMIOExtensionStreamFormat

    init(localizedName: String, streamID: UUID, streamFormat: CMIOExtensionStreamFormat,
         device: CMIOExtensionDevice) {
        self.device = device
        self.streamFormat = streamFormat
        super.init()
        stream = CMIOExtensionStream(
            localizedName: localizedName,
            streamID: streamID,
            direction: .source,
            clockType: .hostTime,
            source: self)
    }

    var formats: [CMIOExtensionStreamFormat] {
        return PSEyeMode.formats.map { mode in
            var desc: CMFormatDescription!
            let dims = CMVideoDimensions(width: mode.w, height: mode.h)
            CMVideoFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                codecType: kCVPixelFormatType_32BGRA,
                width: dims.width,
                height: dims.height,
                extensions: nil,
                formatDescriptionOut: &desc)
            return CMIOExtensionStreamFormat(
                formatDescription: desc,
                maxFrameDuration: CMTime(value: 1, timescale: mode.fps),
                minFrameDuration: CMTime(value: 1, timescale: mode.fps),
                validFrameDurations: nil)
        }
    }

    var activeFormatIndex: Int = 0 {
        didSet {
            if let deviceSource = device.source as? PSEyeDeviceSource {
                deviceSource.setActiveFormatIndex(activeFormatIndex)
            }
        }
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        return [.streamActiveFormatIndex, .streamFrameDuration]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws
        -> CMIOExtensionStreamProperties
    {
        let streamProperties = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) {
            streamProperties.activeFormatIndex = activeFormatIndex
        }
        if properties.contains(.streamFrameDuration) {
            let mode = PSEyeMode.formats[activeFormatIndex]
            streamProperties.frameDuration = CMTime(value: 1, timescale: mode.fps)
        }
        return streamProperties
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let activeFormatIndex = streamProperties.activeFormatIndex {
            self.activeFormatIndex = activeFormatIndex
        }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        return true
    }

    func startStream() throws {
        guard let deviceSource = device.source as? PSEyeDeviceSource else {
            fatalError("Unexpected source type")
        }
        deviceSource.startStreaming()
    }

    func stopStream() throws {
        guard let deviceSource = device.source as? PSEyeDeviceSource else {
            fatalError("Unexpected source type")
        }
        deviceSource.stopStreaming()
    }
}
