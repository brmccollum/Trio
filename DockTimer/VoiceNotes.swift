import Combine
import Foundation

/// Labs: picks a race title ("race three") and paddler names out of what the phone hears during a race.
enum VoiceNotes {
    struct Found: Equatable {
        var title: String?
        /// Roster names in the order they were first said.
        var racers: [String] = []
    }

    /// Words that take the next name back out ("scratch Ava").
    private static let removers: Set<String> = ["scratch", "scratched", "scratching", "remove", "minus", "without"]
    /// Words that put the next word in the race as a name even if it is not on the roster ("add Marcus").
    private static let adders: Set<String> = ["add", "adding", "plus"]
    private static let titles = ["race": "Race", "heat": "Heat"]
    private static let small = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                                "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
                                "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
                               "eighty": 80, "ninety": 90]

    /// What was heard as lower-case words and numbers.
    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Names for the recogniser to expect.
    static func phrases(roster: [String]) -> [String] {
        var all = ["race", "heat", "scratch", "add"]
        for name in roster {
            all.append(name)
            if let first = words(name).first, first != name.lowercased() { all.append(first.capitalized) }
        }
        return all
    }

    /// Goes through `heard` in order and adds what it says to `base`.
    /// A name counts when the whole roster name is said, or just its first word if no one else on the
    /// roster shares that first word.
    static func apply(_ heard: [String], roster: [String], to base: Found = Found()) -> Found {
        var found = base
        let names = roster.map { (name: $0, words: words($0)) }.filter { !$0.words.isEmpty }
            .sorted { $0.words.count > $1.words.count }
        var firstWordCount: [String: Int] = [:]
        for entry in names { firstWordCount[entry.words[0], default: 0] += 1 }

        var i = 0
        while i < heard.count {
            if let kind = titles[heard[i]], let (value, used) = number(heard, at: i + 1) {
                found.title = "\(kind) \(value)"
                i += 1 + used
                continue
            }
            var match: (name: String, used: Int)?
            for entry in names where heard[i...].starts(with: entry.words) {
                match = (entry.name, entry.words.count)
                break
            }
            if match == nil, heard[i].count > 1,
               let entry = names.first(where: { $0.words[0] == heard[i] }), firstWordCount[heard[i]] == 1 {
                match = (entry.name, 1)
            }
            // The phone often spells a name its own way ("Declan" for Declyn): take a near miss.
            if match == nil,
               let entry = names.first(where: { firstWordCount[$0.words[0]] == 1 && soundsLike(heard[i], $0.words[0]) }) {
                match = (entry.name, 1)
            }
            // "scratch Marcus" for someone added by voice who is not on the roster.
            if match == nil, removers.contains(heard[i]), i + 1 < heard.count,
               found.racers.contains(heard[i + 1].capitalized), !roster.contains(heard[i + 1].capitalized) {
                found.racers.removeAll { $0 == heard[i + 1].capitalized }
                i += 2
                continue
            }
            // "add Marcus": someone who is not on the roster.
            if match == nil, adders.contains(heard[i]), i + 1 < heard.count, heard[i + 1].count > 1,
               Int(heard[i + 1]) == nil,
               !names.contains(where: { $0.words[0] == heard[i + 1] || soundsLike(heard[i + 1], $0.words[0]) }) {
                let name = heard[i + 1].capitalized
                found.racers.removeAll { $0 == name }
                found.racers.append(name)
                i += 2
                continue
            }
            if let match {
                found.racers.removeAll { $0 == match.name }
                if !(i > 0 && removers.contains(heard[i - 1])) { found.racers.append(match.name) }
                i += match.used
            } else {
                i += 1
            }
        }
        return found
    }

    /// True when a heard word is probably this name spelled differently: 5 letters or more, the same
    /// consonant sounds in the same order, and one letter apart (two if they are the same length).
    static func soundsLike(_ heard: String, _ name: String) -> Bool {
        guard heard != name, heard.count >= 5, name.count >= 5, abs(heard.count - name.count) <= 2 else { return false }
        let a = skeleton(heard), b = skeleton(name)
        let apart = distance(Array(heard), Array(name))
        return a.count >= 3 && a == b && (apart <= 1 || (apart == 2 && heard.count == name.count))
    }

    /// The consonant sounds of a word: "lochlyn" and "lachlan" both give "lkln".
    private static func skeleton(_ word: String) -> String {
        var text = word
        for (from, to) in [("ch", "k"), ("ck", "k"), ("ph", "f"), ("c", "k"), ("q", "k"), ("z", "s")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        var out = ""
        for letter in text where !"aeiouyh".contains(letter) && out.last != letter { out.append(letter) }
        return out
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where i <= a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...max(b.count, 1) where j <= b.count {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return row[b.count]
    }

    /// A number from 1 to 999 beginning at `index`, as digits ("3") or words ("twenty one"),
    /// and how many words it took.
    private static func number(_ heard: [String], at index: Int) -> (Int, Int)? {
        guard index < heard.count else { return nil }
        let word = heard[index]
        if let value = Int(word) { return (1...999).contains(value) ? (value, 1) : nil }
        if let value = small[word] { return (value, 1) }
        if let value = tens[word] {
            if index + 1 < heard.count, let ones = small[heard[index + 1]], ones < 10 { return (value + ones, 2) }
            return (value, 1)
        }
        return nil
    }
}

/// Keeps one race's voice notes together across the listener's stretches (it starts a fresh one every
/// 45 seconds, and each begins with no words).
@MainActor
final class VoiceNoteTaker: ObservableObject {
    @Published private(set) var found = VoiceNotes.Found()
    /// The last few hundred characters heard during the race, to see what the phone made of it.
    @Published private(set) var heard = ""

    private var raceID: UUID?
    private var stretch: Int?
    private var base = VoiceNotes.Found()
    private var baseHeard = ""
    /// Words at the front of this stretch that were said during an earlier race.
    private var skip = 0
    private var wordsSoFar = 0

    /// Takes the words of the current stretch. Returns true if the notes changed.
    func hear(_ words: [String], stretch: Int, raceID: UUID, roster: [String]) -> Bool {
        if self.stretch != stretch { wordsSoFar = 0 }
        if self.raceID != raceID {
            // A new race in the same stretch of listening: what was said for the last race stays with it.
            skip = self.raceID == nil ? 0 : wordsSoFar
            self.raceID = raceID
            self.stretch = stretch
            base = VoiceNotes.Found()
            baseHeard = ""
            found = base
            heard = ""
        } else if self.stretch != stretch {
            self.stretch = stretch
            base = found
            baseHeard = heard
            skip = 0
        }
        wordsSoFar = words.count
        let words = Array(words.dropFirst(skip))
        let before = (found, heard)
        found = VoiceNotes.apply(words, roster: roster, to: base)
        let all = (baseHeard.isEmpty ? "" : baseHeard + " ") + words.joined(separator: " ")
        heard = String(all.suffix(400))
        return before != (found, heard)
    }
}
