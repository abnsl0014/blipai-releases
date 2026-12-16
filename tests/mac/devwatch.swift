// Watches every audio device while the meeting test plays, and prints a line whenever one
// changes its nominal sample rate or starts or stops running (for any process), or a device
// appears or goes away. The release test builds it on the runner:
//
//   swiftc -O tests/mac/devwatch.swift -o "$RUNNER_TEMP/devwatch"
//
// Usage: devwatch SECONDS   (polls every 100 ms; lines are "epoch ms<TAB>device<TAB>was<TAB>now")
//
// Why: a process tap going to exact zeros on macOS 26 has been tied to the output device
// renegotiating its sample rate. Lining these lines up with the turns the app lost says
// whether that happens on the runner. Reading these properties changes nothing.
import CoreAudio
import Foundation

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
  AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                             mElement: kAudioObjectPropertyElementMain)
}

func deviceIDs() -> [AudioObjectID] {
  var addr = address(kAudioHardwarePropertyDevices)
  var size: UInt32 = 0
  guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
        size > 0 else { return [] }
  var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
  guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr
  else { return [] }
  return ids
}

func name(_ id: AudioObjectID) -> String {
  var addr = address(kAudioObjectPropertyName)
  var value: Unmanaged<CFString>? = nil
  var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
  guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else {
    return "device \(id)"
  }
  return v.takeRetainedValue() as String
}

func rate(_ id: AudioObjectID) -> Int {
  var addr = address(kAudioDevicePropertyNominalSampleRate)
  var value: Float64 = 0
  var size = UInt32(MemoryLayout<Float64>.size)
  return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? Int(value) : -1
}

func running(_ id: AudioObjectID) -> Int {
  var addr = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
  var value: UInt32 = 0
  var size = UInt32(MemoryLayout<UInt32>.size)
  return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? Int(value) : -1
}

setvbuf(stdout, nil, _IOLBF, 0)
let seconds = Double(CommandLine.arguments.dropFirst().first ?? "") ?? 300
let end = Date().addingTimeInterval(seconds)
var last: [String: String] = [:]
var first = true
while Date() < end {
  var seen: [String: String] = [:]
  for id in deviceIDs() {
    let n = name(id)
    seen[n] = "\(rate(id)) Hz, " + (running(id) == 1 ? "running" : "idle")
  }
  let now = Int64(Date().timeIntervalSince1970 * 1000)
  for (n, s) in seen.sorted(by: { $0.key < $1.key }) where last[n] != s {
    print("\(now)\t\(n)\t\(first ? "start" : (last[n] ?? "absent"))\t\(s)")
  }
  for n in last.keys.sorted() where seen[n] == nil {
    print("\(now)\t\(n)\t\(last[n]!)\tgone")
  }
  last = seen
  first = false
  usleep(100_000)
}
