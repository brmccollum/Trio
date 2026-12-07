import CoreLocation
import Foundation

/// Labs: a virtual course (start line, finish line, buoys) placed by GPS, shared by code, and shown on a
/// map with live distances. GPS is a few metres off, so this is for setting up and lining up, not judging.
struct Course: Codable, Equatable, RawRepresentable {
    struct Mark: Codable, Equatable {
        var latitude: Double
        var longitude: Double
        var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    }

    var startA: Mark?
    var startB: Mark?
    var finishA: Mark?
    var finishB: Mark?
    var buoys: [Mark] = []

    var hasMarks: Bool {
        startA != nil || startB != nil || finishA != nil || finishB != nil || !buoys.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case startA, startB, finishA, finishB, buoys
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
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(startA, forKey: .startA)
        try container.encodeIfPresent(startB, forKey: .startB)
        try container.encodeIfPresent(finishA, forKey: .finishA)
        try container.encodeIfPresent(finishB, forKey: .finishB)
        try container.encode(buoys, forKey: .buoys)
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
        lhs.finishA == rhs.finishA && lhs.finishB == rhs.finishB && lhs.buoys == rhs.buoys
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
