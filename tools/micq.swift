// List PS3 Eye mic formats + test AudioQueue-based capture (more low-level than AVCapture).
// Usage: swift micq.swift [seconds]
import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

// --- 1. Show supported formats ---
let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
guard let device = discovery.devices.first(where: { $0.localizedName.contains("USB Camera") || $0.localizedName.contains("Eye") }) else {
    print("PS3 Eye mic not found; devices: \(discovery.devices.map { $0.localizedName })")
    exit(1)
}
print("Device: \(device.localizedName)")
print("Formats:")
for f in device.formats {
    if let asbd = f.formatDescription.audioStreamBasicDescription {
        let sr = asbd.mSampleRate
        let ch = asbd.mChannelsPerFrame
        let bits = asbd.mBitsPerChannel
        let flags = asbd.mFormatFlags
        print(String(format: "  %.0f Hz  %d ch  %d bit  flags=0x%x", sr, ch, bits, flags))
    }
}

// --- 2. Try AudioQueue capture ---
let secs = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 3.0 : 3.0

// find the AudioDeviceID for this mic
var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
var size = UInt32(0)
AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
let count = Int(size) / MemoryLayout<AudioDeviceID>.size
var devIds = [AudioDeviceID](repeating: 0, count: count)
AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devIds)

var micID: AudioDeviceID = 0
for d in devIds {
    var nameSize = UInt32(MemoryLayout<CFString?>.size)
    var name: CFString? = nil
    var nameAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceNameCFString, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    if AudioObjectGetPropertyData(d, &nameAddr, 0, nil, &nameSize, &name) == noErr, let n = name as String? {
        if n.contains("USB Camera") || n.contains("Eye") { micID = d; print("CoreAudio device: \(n) (id \(d))"); break }
    }
}
if micID == 0 { print("no CoreAudio mic device found"); exit(1) }

// configure input stream format: 4ch 16kHz 16-bit
var asbd = AudioStreamBasicDescription(
    mSampleRate: 16000,
    mFormatID: kAudioFormatLinearPCM,
    mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
    mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
    mChannelsPerFrame: 4, mBitsPerChannel: 16, mReserved: 0)

let chans = 4
var sumsq = [Double](repeating: 0, count: chans)
var peaks = [Float](repeating: 0, count: chans)
var total: Int64 = 0
var callbacks = 0

var queue: AudioQueueRef? = nil

final class Ctx {
    var sumsq: [Double] = [Double](repeating: 0, count: chans)
    var peaks: [Float] = [Float](repeating: 0, count: chans)
    var total: Int64 = 0
    var callbacks = 0
}
let ctx = Ctx()

let callback: AudioQueueInputCallback = { inUserData, inAQ, inBuffer, inStartTime, inNumPackets, inPacketDesc in
    let c = Unmanaged<Ctx>.fromOpaque(inUserData!).takeUnretainedValue()
    c.callbacks += 1
    let data = inBuffer.pointee.mAudioData
    let bytes = Int(inBuffer.pointee.mAudioDataByteSize)
    if bytes > 0 {
        let n = bytes / 2 / chans
        let samples = data.assumingMemoryBound(to: Int16.self)
        for i in 0..<n {
            for ch in 0..<chans {
                let v = Float(samples[i * chans + ch]) / 32768.0
                c.sumsq[ch] += Double(v * v)
                if abs(v) > c.peaks[ch] { c.peaks[ch] = abs(v) }
            }
        }
        c.total += Int64(n)
    }
    AudioQueueEnqueueBuffer(inAQ, inBuffer, 0, nil)
}

var status = AudioQueueNewInput(&asbd, callback, Unmanaged.passUnretained(ctx).toOpaque(), nil, nil, 0, &queue)
print("AudioQueueNewInput: \(status)")
if status != noErr { print("failed to create queue: \(status)"); exit(1) }

// bind to the specific device
if let q = queue {
    status = AudioQueueSetProperty(q, kAudioQueueProperty_CurrentDevice, &micID, UInt32(MemoryLayout<AudioDeviceID>.size))
    print("set device: \(status)")

    var bufferSize = UInt32(4096)
    var buf: AudioQueueBufferRef? = nil
    for _ in 0..<3 {
        AudioQueueAllocateBuffer(q, bufferSize, &buf)
        if let b = buf { AudioQueueEnqueueBuffer(q, b, 0, nil) }
    }
    status = AudioQueueStart(q, nil)
    print("AudioQueueStart: \(status) (3=no such device / 1937010543?)")
    if status == noErr {
        print("Recording \(secs)s... (make noise near the Eye)")
        Thread.sleep(forTimeInterval: secs)
        AudioQueueStop(q, true)
    }
}

print("\nCallbacks: \(ctx.callbacks), total samples: \(ctx.total)")
for ch in 0..<chans {
    let rms = ctx.total > 0 ? sqrt(ctx.sumsq[ch] / Double(ctx.total)) : 0
    let db = 20 * log10(max(rms, 1e-6))
    print(String(format: "  ch%d: RMS=%7.4f  peak=%5.3f  (%5.1f dBFS)", ch + 1, rms, ctx.peaks[ch], db))
}
