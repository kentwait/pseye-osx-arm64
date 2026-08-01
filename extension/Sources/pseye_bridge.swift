//
//  pseye_bridge.swift — Swift declarations for the C shim (pseye_capi.h).
//
import Foundation

@_silgen_name("pseye_count") func pseye_count() -> Int32
@_silgen_name("pseye_open") func pseye_open(_ index: Int32) -> OpaquePointer?
@_silgen_name("pseye_init") func pseye_init(_ cam: OpaquePointer, _ width: UInt32, _ height: UInt32, _ fps: UInt32) -> Bool
@_silgen_name("pseye_start") func pseye_start(_ cam: OpaquePointer) -> Bool
@_silgen_name("pseye_stop") func pseye_stop(_ cam: OpaquePointer)
@_silgen_name("pseye_grab_rgb") func pseye_grab_rgb(_ cam: OpaquePointer, _ rgb: UnsafeMutablePointer<UInt8>, _ timeoutMs: UInt32) -> Bool
@_silgen_name("pseye_width") func pseye_width(_ cam: OpaquePointer) -> UInt32
@_silgen_name("pseye_height") func pseye_height(_ cam: OpaquePointer) -> UInt32
@_silgen_name("pseye_fps") func pseye_fps(_ cam: OpaquePointer) -> UInt16
@_silgen_name("pseye_streaming") func pseye_streaming(_ cam: OpaquePointer) -> Bool
@_silgen_name("pseye_set_led") func pseye_set_led(_ cam: OpaquePointer, _ on: Int32)
@_silgen_name("pseye_close") func pseye_close(_ cam: OpaquePointer?)
