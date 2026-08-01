//
//  PSEyeProviderSource.swift
//  The provider owns the device; the device owns the stream and the camera.
//
import CoreMediaIO
import Foundation
import os.log

let log = OSLog(subsystem: "io.github.kentwait.pseye.extension", category: "provider")

class PSEyeProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var deviceSource: PSEyeDeviceSource!

    init(clientQueue: DispatchQueue?, deviceUUID: UUID, sourceUUID: UUID) {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        deviceSource = PSEyeDeviceSource(
            localizedName: "PS3 Eye",
            deviceUUID: deviceUUID,
            sourceUUID: sourceUUID)
        do {
            try provider.addDevice(deviceSource.device)
            os_log("device added", log: log, type: .info)
        } catch {
            os_log("failed to add device: %@", log: log, type: .fault, error.localizedDescription)
            fatalError("Failed to add device \(error.localizedDescription)")
        }
    }

    func connect(to client: CMIOExtensionClient) throws {
        os_log("client connected: %@", log: log, type: .info, client)
    }

    func disconnect(from client: CMIOExtensionClient) {
        os_log("client disconnected", log: log, type: .info)
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        return [.providerName, .providerManufacturer]
    }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws
        -> CMIOExtensionProviderProperties
    {
        let providerProperties = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerName) {
            providerProperties.name = "PS3 Eye Provider"
        }
        if properties.contains(.providerManufacturer) {
            providerProperties.manufacturer = "Sony Computer Entertainment"
        }
        return providerProperties
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {
    }
}
