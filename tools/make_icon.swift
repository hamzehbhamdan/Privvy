// Draws the 1024 px app icon: muted green tile with a serif "F" (Finances). Run: swift tools/make_icon.swift <out.png>
import AppKit
let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
NSColor(srgbRed: 0x48/255, green: 0x72/255, blue: 0x65/255, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: size, height: size).fill()
let font = NSFont(descriptor: NSFont.systemFont(ofSize: 600, weight: .medium).fontDescriptor.withDesign(.serif)!, size: 600)!
let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(srgbRed: 0xF7/255, green: 0xF6/255, blue: 0xF5/255, alpha: 1)]
let s = NSAttributedString(string: "F", attributes: attrs)
let b = s.size()
s.draw(at: NSPoint(x: (size - b.width) / 2, y: (size - b.height) / 2 - 10))
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
