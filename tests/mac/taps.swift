// Lists this session's key listeners (event taps): who owns each one, and whether macOS
// still has it switched on. macOS switches a tap off when its owner answers too slowly.
//   swiftc -O tests/mac/taps.swift -o "$RUNNER_TEMP/taps" && "$RUNNER_TEMP/taps" [NAME]
import CoreGraphics
import Darwin
import Foundation

let wanted = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
var count: UInt32 = 0
_ = CGGetEventTapList(0, nil, &count)
let room = Int(count) + 8
let list = UnsafeMutablePointer<CGEventTapInformation>.allocate(capacity: room)
_ = CGGetEventTapList(UInt32(room), list, &count)
for i in 0..<Int(count) {
  let tap = list[i]
  var path = [CChar](repeating: 0, count: 4096)
  let length = proc_pidpath(tap.tappingProcess, &path, UInt32(path.count))
  let name = length > 0 ? (String(cString: path) as NSString).lastPathComponent : "?"
  if !wanted.isEmpty && name != wanted { continue }
  print("\(name) pid=\(tap.tappingProcess) \(tap.enabled ? "ON" : "OFF") avg=\(Int(tap.avgUsecLatency / 1000))ms max=\(Int(tap.maxUsecLatency / 1000))ms")
}
