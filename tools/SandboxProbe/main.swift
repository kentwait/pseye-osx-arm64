// Sandboxed USB access probe v2: logs to os_log (visible via `log show`)
// AND writes to the app container, so we can see results when launched
// via `open` (sandbox enforced) vs directly (sandbox may be relaxed).
import Foundation
import os.log

@_silgen_name("pseye_count") func pseye_count() -> Int32
@_silgen_name("pseye_open") func pseye_open(_ index: Int32) -> UnsafeMutableRawPointer?
@_silgen_name("pseye_init") func pseye_init(_ cam: UnsafeMutableRawPointer, _ w: UInt32, _ h: UInt32, _ fps: UInt16) -> Bool
@_silgen_name("pseye_close") func pseye_close(_ cam: UnsafeMutableRawPointer?)
@_silgen_name("pseye_width") func pseye_width(_ cam: UnsafeMutableRawPointer) -> UInt32
@_silgen_name("pseye_height") func pseye_height(_ cam: UnsafeMutableRawPointer) -> UInt32

let log = OSLog(subsystem: "io.github.kentwait.pseye.sandbox-probe", category: "probe")
func report(_ msg: String) {
    os_log("%{public}@", log: log, type: .info, msg)
    print(msg)
}

// 1. Sandbox state
var sandboxExt = "unknown"
if let sb = Bundle.main.object(forInfoDictionaryKey: "SandboxState") {
    sandboxExt = "\(sb)"
}
report("=== SandboxProbe v2 ===")
report("euid=\(geteuid()) sandbox-flag=\(sandboxExt)")
if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "io.github.kentwait.pseye.sandbox-probe") {
    report("container=\(container.path)")
}

// 2. USB probe
let n = pseye_count()
report("pseye_count = \(n)")
var lines = ["pseye_count = \(n)"]
if n > 0 {
    if let cam = pseye_open(0) {
        let ok = pseye_init(cam, 640, 480, 60)
        report("pseye_init = \(ok)")
        lines.append("pseye_init = \(ok)")
        if ok {
            report("mode = \(pseye_width(cam))x\(pseye_height(cam))")
            lines.append("mode = \(pseye_width(cam))x\(pseye_height(cam))")
        }
        pseye_close(cam)
    } else {
        report("pseye_open failed")
        lines.append("pseye_open failed")
    }
}

// 3. write results into the app container (guaranteed writable under sandbox)
let out = lines.joined(separator: "\n")
let containerBase = NSHomeDirectory() + "/Library/Containers/io.github.kentwait.pseye.sandbox-probe/Data"
let containerPath = containerBase + "/result.txt"
do {
    try FileManager.default.createDirectory(atPath: containerBase, withIntermediateDirectories: true)
    try out.write(toFile: containerPath, atomically: true, encoding: .utf8)
    report("WROTE \(containerPath)")
} catch {
    report("write failed \(containerPath): \(error.localizedDescription)")
}
report("=== done ===")
