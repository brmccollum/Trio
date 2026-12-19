import CoreLocation
import Foundation

/// Labs: a virtual course (start line, finish line, buoys) placed by GPS, shared by code, and shown on a
/// map with live distances. GPS is a few metres off, so this is for setting up and lining up, not judging.
struct Course: Codable, Equatable, RawRepresentable {
    struct Mark: Codable, Equatable {
        var latitude: Double
        var longitude: Double
        /// A name from the map it came from ("Buoy 2"). Optional so older courses load.
        var name: String?
        var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    }

    var startA: Mark?
    var startB: Mark?
    var finishA: Mark?
    var finishB: Mark?
    var buoys: [Mark] = []
    /// A guide line: it starts at a spot marked by standing there (`lineA`), and its other end is dragged
    /// into place on the timer's Video screen (`lineB`). Optional so older courses load.
    var lineA: Mark?
    var lineB: Mark?

    var hasMarks: Bool {
        startA != nil || startB != nil || finishA != nil || finishB != nil || !buoys.isEmpty || lineA != nil
    }

    private enum CodingKeys: String, CodingKey {
        case startA, startB, finishA, finishB, buoys, lineA, lineB
    }

    init() {}

    // String-backed RawRepresentable's Codable defaults would call rawValue again.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        startA = try container.decodeIfPresent(Mark.self, forKey: .startA)
        startB = try container.decodeIfPresent(Mark.self, forKey: .startB)
        finishA = try container.decodeIfPresent(Mark.self, forKey: .finishA)
        finishB = try container.decodeIfPresent(Mark.self, forKey: .finishB)
        buoys = try container.decodeIfPresent([Mark].self, forKey: .buoys) ?? []
        lineA = try container.decodeIfPresent(Mark.self, forKey: .lineA)
        lineB = try container.decodeIfPresent(Mark.self, forKey: .lineB)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(startA, forKey: .startA)
        try container.encodeIfPresent(startB, forKey: .startB)
        try container.encodeIfPresent(finishA, forKey: .finishA)
        try container.encodeIfPresent(finishB, forKey: .finishB)
        try container.encode(buoys, forKey: .buoys)
        try container.encodeIfPresent(lineA, forKey: .lineA)
        try container.encodeIfPresent(lineB, forKey: .lineB)
    }

    init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8), let course = try? JSONDecoder().decode(Course.self, from: data) else {
            return nil
        }
        self = course
    }

    var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func == (lhs: Course, rhs: Course) -> Bool {
        lhs.startA == rhs.startA && lhs.startB == rhs.startB &&
        lhs.finishA == rhs.finishA && lhs.finishB == rhs.finishB && lhs.buoys == rhs.buoys &&
        lhs.lineA == rhs.lineA && lhs.lineB == rhs.lineB
    }

    /// A short text anyone can paste into Dock Timer to load the same course.
    var shareCode: String { "DTCOURSE1:" + Data(rawValue.utf8).base64EncodedString() }

    static func from(code text: String) -> Course? {
        guard let range = text.range(of: "DTCOURSE1:") else { return nil }
        let code = text[range.upperBound...].prefix { !$0.isWhitespace }
        guard let data = Data(base64Encoded: String(code)), let raw = String(data: data, encoding: .utf8) else { return nil }
        return Course(rawValue: raw)
    }

    /// Buoys from plain coordinates, one pair per line as decimal degrees: "47.33914, -122.58457".
    /// Anything else on the line (a name, a number) is ignored. Latitude comes first.
    static func marks(fromCoordinates text: String) -> [Mark] {
        text.split(whereSeparator: \.isNewline).compactMap { line -> Mark? in
            var numbers: [Double] = []
            var current = ""
            for character in line + " " {
                if character.isNumber || character == "." || (character == "-" && current.isEmpty) {
                    current.append(character)
                } else {
                    // Only numbers with a decimal point count, so "Buoy 3" is not read as a latitude.
                    if current.contains("."), let value = Double(current) { numbers.append(value) }
                    current = ""
                }
            }
            guard numbers.count >= 2, abs(numbers[0]) <= 90, abs(numbers[1]) <= 180 else { return nil }
            return Mark(latitude: numbers[0], longitude: numbers[1])
        }
    }

    /// The legs of the course: buoy to buoy in order, and back to the first when there are three or more.
    var legs: [(from: Mark, to: Mark)] {
        guard buoys.count >= 2 else { return [] }
        var out: [(from: Mark, to: Mark)] = []
        for index in 1..<buoys.count { out.append((buoys[index - 1], buoys[index])) }
        if buoys.count >= 3, let last = buoys.last, let first = buoys.first { out.append((last, first)) }
        return out
    }

    var startMid: Mark? { mid(startA, startB) }
    var finishMid: Mark? { mid(finishA, finishB) }

    private func mid(_ a: Mark?, _ b: Mark?) -> Mark? {
        guard let a, let b else { return nil }
        return Mark(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
    }
}

/// Flat-earth geometry around a point: fine over a regatta course.
enum CourseMath {
    /// Metres east and north of `origin`.
    static func local(_ p: Course.Mark, from origin: Course.Mark) -> (x: Double, y: Double) {
        let r = 6_371_000.0
        let x = (p.longitude - origin.longitude) * .pi / 180 * r * cos(origin.latitude * .pi / 180)
        let y = (p.latitude - origin.latitude) * .pi / 180 * r
        return (x, y)
    }

    /// The spot `east` and `north` metres from `origin` (the reverse of `local`).
    static func mark(east: Double, north: Double, from origin: Course.Mark) -> Course.Mark {
        let r = 6_371_000.0
        return Course.Mark(latitude: origin.latitude + north / r * 180 / .pi,
                           longitude: origin.longitude + east / (r * cos(origin.latitude * .pi / 180)) * 180 / .pi)
    }

    /// Compass bearing from one mark to another, degrees from true north.
    static func bearing(from a: Course.Mark, to b: Course.Mark) -> Double {
        let p = local(b, from: a)
        let degrees = atan2(p.x, p.y) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    static func compassWord(_ bearing: Double) -> String {
        ["N", "NE", "E", "SE", "S", "SW", "W", "NW"][Int((bearing + 22.5) / 45) % 8]
    }

    /// Distance from `p` to the line through a and b (signed: positive on the same side as `reference`).
    static func distance(from p: Course.Mark, toLine a: Course.Mark, _ b: Course.Mark, reference: Course.Mark?) -> Double {
        let bb = local(b, from: a), pp = local(p, from: a)
        let length = max(0.01, (bb.x * bb.x + bb.y * bb.y).squareRoot())
        let side = (bb.x * pp.y - bb.y * pp.x) / length
        guard let reference else { return abs(side) }
        let rr = local(reference, from: a)
        let refSide = bb.x * rr.y - bb.y * rr.x
        return refSide >= 0 ? side : -side
    }
}

/// Buoys from a shared SARTopo or CalTopo map link (`https://sartopo.com/m/XXXX`): its markers, by name.
enum MapLink {
    struct Found: Identifiable {
        let id = UUID()
        var mark: Course.Mark
        var title: String
        var picked: Bool
    }

    /// The first SARTopo/CalTopo map link in a piece of text.
    static func mapAddress(in text: String) -> (host: String, id: String)? {
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            guard let url = URL(string: String(word)) ?? URL(string: "https://" + word),
                  let host = url.host?.lowercased() else { continue }
            let site = host.hasSuffix("sartopo.com") ? "sartopo.com" : host.hasSuffix("caltopo.com") ? "caltopo.com" : nil
            let parts = url.path.split(separator: "/")
            guard let site, parts.count >= 2, parts[0] == "m", parts[1].allSatisfy({ $0.isLetter || $0.isNumber }) else { continue }
            return (site, String(parts[1]))
        }
        return nil
    }

    /// The markers in the site's answer for a map, named ones that look like buoys ticked.
    static func markers(in data: Data) -> [Found] {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = top["result"] as? [String: Any],
              let state = result["state"] as? [String: Any],
              let features = state["features"] as? [[String: Any]] else { return [] }
        var found: [Found] = []
        for feature in features {
            guard let properties = feature["properties"] as? [String: Any], properties["class"] as? String == "Marker",
                  let geometry = feature["geometry"] as? [String: Any], geometry["type"] as? String == "Point",
                  let point = geometry["coordinates"] as? [Any], point.count >= 2,
                  let longitude = (point[0] as? NSNumber)?.doubleValue, let latitude = (point[1] as? NSNumber)?.doubleValue,
                  abs(latitude) <= 90, abs(longitude) <= 180 else { continue }
            let title = ((properties["title"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            found.append(Found(mark: Course.Mark(latitude: latitude, longitude: longitude, name: title.isEmpty ? nil : title),
                               title: title.isEmpty ? "No name" : title, picked: false))
        }
        found.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        // Tick the ones called a buoy (however it is spelled) or a mark; if none are, tick them all.
        let words = ["buoy", "bouy", "bouey", "boey", "mark"]
        var any = false
        for index in found.indices where words.contains(where: found[index].title.lowercased().contains) {
            found[index].picked = true
            any = true
        }
        if !any { for index in found.indices { found[index].picked = true } }
        return found
    }

    static func fetch(host: String, id: String) async throws -> [Found] {
        guard let url = URL(string: "https://\(host)/api/v1/map/\(id)/since/0") else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("DockTimer", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        return markers(in: data)
    }
}
