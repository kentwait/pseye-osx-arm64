// stop_start_test.swift — exercises PSEyeServer.stop()/start() repeatedly,
// the exact path that crashed (SIGABRT in libusb_cancel_transfer).
import Foundation

let server = PSEyeServer()
server.mode = .vga

print("start #1:", server.start())
Thread.sleep(forTimeInterval: 1.5)
print("stop #1: called")
server.stop()
print("stop #1: returned")

print("start #2:", server.start())
Thread.sleep(forTimeInterval: 1.5)
print("stop #2: called")
server.stop()
print("stop #2: returned")

print("start #3:", server.start())
Thread.sleep(forTimeInterval: 1.5)
server.stop()
print("ALL STOP/START CYCLES COMPLETED WITHOUT CRASH")
