// A real left click at a point on the screen, as a mouse makes it (the pointer moves there first).
//   swiftc -O tests/mac/click.swift -o click && ./click X Y
import CoreGraphics
import Darwin
import Foundation

guard CommandLine.arguments.count == 3, let x = Double(CommandLine.arguments[1]), let y = Double(CommandLine.arguments[2]) else {
  print("usage: click X Y"); exit(2)
}
let p = CGPoint(x: x, y: y)
let source = CGEventSource(stateID: .hidSystemState)
func post(_ type: CGEventType, _ at: CGPoint) {
  CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
  usleep(60_000)
}
for i in stride(from: 6.0, through: 0.0, by: -1.0) { post(.mouseMoved, CGPoint(x: x - 8 * i, y: y)) }
usleep(250_000)
post(.leftMouseDown, p)
post(.leftMouseUp, p)
print("clicked at \(Int(x)),\(Int(y))")
