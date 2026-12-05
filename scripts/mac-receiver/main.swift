// Dock Timer's receiver for the Mac: takes race videos sent by a paired iPhone on the same Wi-Fi and
// saves them in ~/DockTimerVideos. Build and install with scripts/mac-receiver/install.sh.
//
//   receiver pair   show the pairing code (QR) to scan with the iPhone camera
//   receiver run    listen for the phone (the installer keeps this running)
import CoreImage
import Foundation
import Network

let home = FileManager.default.homeDirectoryForCurrentUser
let settings = home.appendingPathComponent(".docktimer", isDirectory: true)
let keyFile = settings.appendingPathComponent("key")
let folder = home.appendingPathComponent("DockTimerVideos", isDirectory: true)
let macName = Host.current().localizedName ?? "Mac"

func log(_ text: String) {
    print("\(ISO8601DateFormatter().string(from: Date())) \(text)")
    fflush(stdout)
}

/// The secret shared with the phone. Made once, readable only by this user, never leaves this Mac
/// except inside the pairing code.
func loadKey() -> Data {
    if let key = try? Data(contentsOf: keyFile), key.count == 32 { return key }
    try? FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    var bytes = [UInt8](repeating: 0, count: 32)
    precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
    let key = Data(bytes)
    FileManager.default.createFile(atPath: keyFile.path, contents: key, attributes: [.posixPermissions: 0o600])
    return key
}

func pair() {
    var parts = URLComponents()
    parts.scheme = "docktimer"
    parts.host = "pair"
    parts.queryItems = [URLQueryItem(name: "key", value: loadKey().base64EncodedString()),
                        URLQueryItem(name: "name", value: macName)]
    let link = parts.url!.absoluteString.replacingOccurrences(of: "+", with: "%2B")
    let filter = CIFilter(name: "CIQRCodeGenerator")!
    filter.setValue(Data(link.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    let image = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
    let picture = settings.appendingPathComponent("pair.png")
    let context = CIContext()
    try! context.writePNGRepresentation(of: image, to: picture, format: .RGBA8,
                                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: picture.path)
    if CommandLine.arguments.contains("--link") { print(link) }
    print("Pairing code saved to \(picture.path). Point the iPhone camera at it and tap the Dock Timer banner.")
    print("Anyone who scans it can send videos to this Mac, so don't share the picture.")
}

/// Only plain file names: nothing that could climb out of the folder.
func safeName(_ name: String) -> String? {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    guard !name.isEmpty, name.count < 120, !name.hasPrefix("."),
          name.unicodeScalars.allSatisfy(allowed.contains),
          name.hasSuffix(".mov") || name.hasSuffix(".json") || name.hasSuffix(".m4a") else { return nil }
    return name
}

func serve(_ connection: NWConnection) async {
    defer { connection.cancel() }
    do {
        while true {
            let length = try await connection.receiveExactly(4).reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length < 4096 else { return }
            let header = try JSONDecoder().decode(MacLinkWire.Header.self, from: try await connection.receiveExactly(length))
            guard let name = safeName(header.name), header.size >= 0, header.size < 20_000_000_000 else { return }
            let target = folder.appendingPathComponent(name)
            let existing = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? nil
            // Results files are small and can change (a finish moved); videos are the same if the size is.
            if name.hasSuffix(".mov") || name.hasSuffix(".m4a"), existing == header.size {
                try await connection.sendAll(Data([MacLinkWire.skip]))
                continue
            }
            try await connection.sendAll(Data([MacLinkWire.send]))
            let partial = folder.appendingPathComponent("." + name + ".part")
            FileManager.default.createFile(atPath: partial.path, contents: nil)
            let file = try FileHandle(forWritingTo: partial)
            var left = header.size
            do {
                while left > 0 {
                    let data = try await connection.receiveExactly(Int(min(left, Int64(MacLinkWire.chunk))))
                    try file.write(contentsOf: data)
                    left -= Int64(data.count)
                }
                try file.close()
            } catch {
                try? file.close()
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
            _ = try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: partial, to: target)
            if name.hasSuffix(".mov") { log("saved \(name) (\(header.size / 1_000_000) MB)") }
            try await connection.sendAll(Data([MacLinkWire.saved]))
        }
    } catch {
        // The phone hangs up when it has nothing more to send.
    }
}

func run() -> Never {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let listener = try! NWListener(using: MacLinkWire.parameters(key: loadKey()))
    listener.service = NWListener.Service(name: macName, type: MacLinkWire.service)
    listener.newConnectionHandler = { connection in
        connection.start(queue: .global())
        Task { await serve(connection) }
    }
    listener.stateUpdateHandler = { state in
        switch state {
        case .ready: log("listening as \"\(macName)\", saving to \(folder.path)")
        case .failed(let error): log("stopped: \(error)"); exit(1)
        default: break
        }
    }
    listener.start(queue: .main)
    dispatchMain()
}

switch CommandLine.arguments.dropFirst().first {
case "pair": pair()
case "run": run()
default: print("usage: receiver pair | run")
}
