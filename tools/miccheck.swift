// Mic channel checker for the PS3 Eye (4ch @ 16kHz).
// Records N seconds from the PS3 Eye mic and prints per-channel RMS + peak.
// Usage: swift miccheck.swift [seconds]
import AVFoundation
import Foundation

let secs = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 3.0 : 3.0

guard let device = AVCaptureDevice.devices(for: .audio).first(where: { $0.localizedName.contains("USB Camera") || $0.localizedName.contains("Eye") }) else {
    print("PS3 Eye mic device not found. Devices:", AVCaptureDevice.devices(for: .audio).map { $0.localizedName })
    exit(1)
}
print("Using device: \(device.localizedName)")

let session = AVCaptureSession()
session.beginConfiguration()
guard let input = try? AVCaptureDeviceInput(device: device) else { print("cannot open input"); exit(1) }
session.addInput(input)
session.commitConfiguration()

let output = AVCaptureAudioDataOutput()
let queue = DispatchQueue(label: "audio")
var buffers: [AVCaptureAudioDataOutput?] = [output]
session.addOutput(output)

// find channel count from the device's active format
var channelCount = 0
if let fmt = device.activeFormat.formatDescription as CMFormatDescription? {
    let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)
    channelCount = Int(asbd?.pointee.mChannelsPerFrame ?? 0)
}
print("Active format channels: \(channelCount), sample rate: \(device.activeFormat.formatDescription.audioStreamBasicDescription?.mSampleRate ?? 0)")

// Per-channel accumulators
let chans = max(channelCount, 1)
var sumsq = [Double](repeating: 0, count: chans)
var peaks = [Float](repeating: 0, count: chans)
var totalSamples: Int64 = 0
var callbackCount = 0

output.setSampleBufferDelegate(Delegate(), queue: queue)

final class Delegate: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    var onBuffer: ((CMSampleBuffer) -> Void)?
    func captureOutput(_ output: AVCaptureAudioDataOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        onBuffer?(sampleBuffer)
    }
}

let del = Delegate()
output.setSampleBufferDelegate(del, queue: queue)
del.onBuffer = { sb in
    callbackCount += 1
    // Audio sample buffers expose PCM via an AudioBufferList, not a data buffer.
    var abl = AudioBufferList()
    var size: Int = 0
    let st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
        sb, bufferListSizeNeededOut: &size, bufferListOut: &abl, bufferListSize: MemoryLayout<AudioBufferList>.size,
        blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
    guard st == noErr else { return }
    let ab = abl.mBuffers
    guard let data = ab.mData else { return }
    let n = Int(ab.mDataByteSize) / 2 / chans
    let samples = data.assumingMemoryBound(to: Int16.self)
    for i in 0..<n {
        for c in 0..<chans {
            let v = Float(samples[i * chans + c]) / 32768.0
            sumsq[c] += Double(v * v)
            if abs(v) > peaks[c] { peaks[c] = abs(v) }
        }
    }
    totalSamples += Int64(n)
}

session.startRunning()
print("Recording \(secs)s... (speak / make noise near the Eye)")
Thread.sleep(forTimeInterval: secs)
session.stopRunning()

print("\nCallbacks: \(callbackCount), total samples: \(totalSamples)")
print("TCC mic auth: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) (0=notDetermined 1=restricted 2=denied 3=authorized)")
print("\nPer-channel results (16-bit PCM, normalized to [-1,1]):")
for c in 0..<chans {
    let rms = totalSamples > 0 ? sqrt(sumsq[c] / Double(totalSamples)) : 0
    let db = 20 * log10(max(rms, 1e-6))
    print(String(format: "  ch%d: RMS=%7.4f  peak=%5.3f  (%5.1f dBFS)", c + 1, rms, peaks[c], db))
}
