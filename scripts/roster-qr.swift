// Makes a QR code that loads a roster into Dock Timer when scanned with the iPhone Camera.
// usage: swift scripts/roster-qr.swift roster.txt out.png
// roster.txt: one paddler per line, optional group number after a comma ("Ava Smith, 2").
// Keep the roster file and the picture out of the repository: they hold children's names.
import AppKit
import CoreImage

let args = CommandLine.arguments
guard args.count == 3, let text = try? String(contentsOfFile: args[1], encoding: .utf8) else {
    print("usage: swift roster-qr.swift roster.txt out.png"); exit(1)
}
let packed = Data(text.utf8).base64EncodedString()
    .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
let link = "docktimer://roster?d=" + packed
guard let filter = CIFilter(name: "CIQRCodeGenerator") else { exit(1) }
filter.setValue(Data(link.utf8), forKey: "inputMessage")
filter.setValue("L", forKey: "inputCorrectionLevel")
guard let small = filter.outputImage else { print("too long for one QR code (\(link.count) characters)"); exit(1) }
let image = small.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
let rep = NSBitmapImageRep(ciImage: image)
// White border so the Camera finds the code.
let side = rep.pixelsWide + 96
let canvas = NSImage(size: NSSize(width: side, height: side))
canvas.lockFocus()
NSColor.white.setFill(); NSRect(x: 0, y: 0, width: side, height: side).fill()
rep.draw(in: NSRect(x: 48, y: 48, width: rep.pixelsWide, height: rep.pixelsHigh))
canvas.unlockFocus()
guard let tiff = canvas.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: args[2]))
print("wrote \(args[2]): \(text.split(whereSeparator: \.isNewline).count) names, link \(link.count) characters")
