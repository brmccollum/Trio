import AVFoundation
import SwiftUI

/// Try-out features, kept apart from the main app. Nothing here changes a race unless a button says so.
struct LabsView: View {
    @ObservedObject var timer: RaceTimer
    @AppStorage("labsOn") private var labsOn = false
    @AppStorage("labsTagging") private var labsTagging = false
    @AppStorage("labsMultiRace") private var labsMultiRace = false
    @AppStorage("labsVoiceNotes") private var labsVoiceNotes = false

    var body: some View {
        List {
            Section {
                Toggle("Labs features on", isOn: $labsOn)
            } footer: {
                Text("Beta features to try. They may change or go away, and they don't change your races unless you press a button that says so.")
            }
            if labsOn {
                labs
            }
        }
        .navigationTitle("Labs (beta)")
    }

    @ViewBuilder
    private var labs: some View {
        Section {
            Toggle("Multi-race link", isOn: $labsMultiRace)
        } header: {
            Text("Several races at once")
        } footer: {
            Text("Time up to 4 races at once, with one tap pad each. Start another race by hand or from a linked starter phone. The starter phone sees finishes live. Turn off to go back to the normal screen.")
        }
        Section {
            Toggle("Tag videos with GPS and exact time", isOn: $labsTagging)
            NavigationLink {
                UploadPackageList(timer: timer)
            } label: {
                Label("Share for upload", systemImage: "square.and.arrow.up.on.square")
            }
            NavigationLink {
                DistanceView()
            } label: {
                Label("Measure distance", systemImage: "ruler")
            }
            NavigationLink {
                CourseView()
            } label: {
                Label("Course: virtual lines and buoys", systemImage: "map")
            }
        } header: {
            Text("GPS and time")
        } footer: {
            Text("With tagging on, each race keeps where it was timed and its start as an exact clock time (from internet time), and race videos and saved clips carry the same tags. Asks for location the first time.")
        }
        Section {
                NavigationLink {
                    PhotoFinishList(timer: timer)
                } label: {
                    Label("Photo finish", systemImage: "camera.metering.matrix")
                }
                NavigationLink {
                    NameRacesList(timer: timer)
                } label: {
                    Label("Name the finishers", systemImage: "person.text.rectangle")
                }
                NavigationLink {
                    RosterView()
                } label: {
                    Label("Roster", systemImage: "person.3")
                }
                NavigationLink {
                    StatsView(timer: timer)
                } label: {
                    Label("Timing stats", systemImage: "chart.bar")
                }
        } header: {
            Text("Finishes")
        }
        Section {
            Toggle("Voice notes during a race", isOn: $labsVoiceNotes)
            NavigationLink {
                VoiceNotesHelp(heard: nil)
            } label: {
                Label("How to talk to it", systemImage: "questionmark.bubble")
            }
        } header: {
            Text("Voice notes")
        } footer: {
            Text("While a race is running the phone listens to you. Say \"race three\" (or \"heat three\") to title the race. Say names from your roster to list who is in it; a first name is enough unless two paddlers share it. Say \"add\" then a name for someone not on the roster, and \"scratch\" then a name to take one back out. Names are listed as in the race, not as the finish order. Asks for the microphone and speech recognition the first time. With several races at once, what you say goes to the newest race.")
        }
    }
}

private var allRaces: (RaceTimer) -> [Race] = { timer in
    (timer.current.map { [$0] } ?? []) + timer.history
}

private func raceTitle(_ race: Race) -> String {
    race.label
}

// MARK: - Photo finish

struct PhotoFinishList: View {
    @ObservedObject var timer: RaceTimer

    var body: some View {
        let races = allRaces(timer).filter { $0.video != nil }
        List(races) { race in
            NavigationLink {
                PhotoFinishView(timer: timer, raceID: race.id)
            } label: {
                VStack(alignment: .leading) {
                    Text(raceTitle(race)).font(.headline)
                    Text("\(race.splits.count) finishes").font(.subheadline).foregroundColor(.secondary)
                }
            }
        }
        .overlay {
            if races.isEmpty {
                Text("Film a race in Video mode first.").foregroundColor(.secondary)
            }
        }
        .navigationTitle("Photo finish")
    }
}

@MainActor
final class PhotoFinishModel: ObservableObject {
    @Published var progress = 0.0
    @Published var result: LineScan.Result?
    @Published var image: CGImage?
    @Published var error: String?
    private var started = false

    func run(url: URL, line: FinishLine, from: Double, to: Double) {
        guard !started else { return }
        started = true
        Task {
            do {
                let result = try await LineScan.scan(
                    url: url, line: (CGPoint(x: line.x1, y: line.y1), CGPoint(x: line.x2, y: line.y2)),
                    from: from, to: to,
                    progress: { value in Task { @MainActor in self.progress = value } })
                self.image = LineScan.stripImage(result)
                self.result = result
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// The finish line over time as one picture, your finishes (orange) and the boats it found (green).
struct PhotoFinishView: View {
    @ObservedObject var timer: RaceTimer
    let raceID: UUID
    @AppStorage("finishLine") private var defaultLine = FinishLine()
    @StateObject private var model = PhotoFinishModel()
    @State private var zoom: CGFloat = 1
    @State private var selected: Double?

    private var race: Race? { timer.race(id: raceID) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Each thin slice is the picture under your neon line at one moment, laid side by side: time runs left to right. A boat shows up as a shape; its left edge is the bow reaching the line. Orange = your finishes, green = boats it found. Tap the picture to pick a moment.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                if let error = model.error {
                    Text(error).foregroundColor(.red)
                } else if let result = model.result, let image = model.image, let race {
                    strip(result, image: image, race: race)
                    zoomControls
                    selectionPanel(race)
                    suggestions(result, race: race)
                } else {
                    ProgressView(value: model.progress) {
                        Text("Reading the finish line from the video…")
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Photo finish")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: start)
    }

    private func start() {
        guard let race, let file = race.video else { return }
        let videoStart = race.videoStart ?? 0
        Task {
            let duration = (try? await AVURLAsset(url: Store.videoURL(file)).load(.duration).seconds) ?? 0
            // From 3 s before the first finish to 2 s after the last (or the last 20 s of video).
            var from = max(0, duration - 20), to = duration
            if let first = race.splits.first, let last = race.splits.last {
                from = max(0, first - 3 - videoStart)
                to = min(duration, last + 2 - videoStart)
            }
            model.run(url: Store.videoURL(file), line: race.line ?? defaultLine, from: from, to: to)
        }
    }

    // Video seconds <-> race time.
    private func raceTime(_ videoTime: Double, _ race: Race) -> Double { videoTime + (race.videoStart ?? 0) }

    private func column(of videoTime: Double, in result: LineScan.Result) -> Int {
        var lo = 0, hi = result.times.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if result.times[mid] < videoTime { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func strip(_ result: LineScan.Result, image: CGImage, race: Race) -> some View {
        let columns = result.times.count
        let width = CGFloat(columns) * zoom
        let height: CGFloat = 200
        let x: (Double) -> CGFloat = { CGFloat(column(of: $0, in: result)) * zoom }
        return ScrollView(.horizontal, showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: width, height: height)
                ForEach(Array(race.splits.enumerated()), id: \.offset) { index, split in
                    let videoTime = split - (race.videoStart ?? 0)
                    if videoTime >= result.times.first ?? 0, videoTime <= result.times.last ?? 0 {
                        mark(at: x(videoTime), height: height, color: .orange, label: "\(index + 1)", top: false)
                    }
                }
                ForEach(Array(result.crossings.enumerated()), id: \.offset) { _, crossing in
                    let y0 = CGFloat(crossing.from) * height, y1 = CGFloat(crossing.to) * height
                    Rectangle()
                        .fill(Color.green)
                        .frame(width: 3, height: max(6, y1 - y0))
                        .offset(x: x(crossing.time) - 1, y: y0)
                }
                if let selected {
                    Rectangle().fill(Neon.line).frame(width: 2, height: height).offset(x: x(selected) - 1)
                }
                // One tick per second along the bottom.
                ForEach(Array(stride(from: ceil(result.times.first ?? 0), through: result.times.last ?? 0, by: 1)), id: \.self) { second in
                    Text(formatTime(raceTime(second, race)))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.secondary)
                        .fixedSize()
                        .offset(x: x(second), y: height + 2)
                }
            }
            .frame(width: width, height: height + 16, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { location in
                let index = min(max(0, Int(location.x / zoom)), columns - 1)
                selected = result.times[index]
            }
        }
    }

    private func mark(at x: CGFloat, height: CGFloat, color: Color, label: String, top: Bool) -> some View {
        VStack(spacing: 0) {
            Text(label).font(.caption2.weight(.bold)).foregroundColor(.black)
                .padding(.horizontal, 3).background(color).clipShape(Capsule())
            Rectangle().fill(color.opacity(0.8)).frame(width: 2, height: height - 14)
        }
        .fixedSize()
        .offset(x: x - 1)
    }

    private var zoomControls: some View {
        HStack {
            Text("Zoom").font(.subheadline)
            Button { zoom = max(0.25, zoom / 2) } label: { Image(systemName: "minus.magnifyingglass") }
            Text(String(format: "%.2g×", zoom)).font(.subheadline.monospacedDigit())
            Button { zoom = min(8, zoom * 2) } label: { Image(systemName: "plus.magnifyingglass") }
            Spacer()
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private func selectionPanel(_ race: Race) -> some View {
        if let selected {
            let time = raceTime(selected, race)
            let nearest = race.splits.enumerated().min { abs($0.element - time) < abs($1.element - time) }
            VStack(alignment: .leading, spacing: 8) {
                Text("Picked \(formatPrecise(time))").font(.headline.monospacedDigit())
                HStack {
                    if let nearest, abs(nearest.element - time) < 2 {
                        Button("Set finish #\(nearest.offset + 1) here") {
                            timer.setSplit(raceID: raceID, index: nearest.offset, to: time)
                        }
                    }
                    Button("Add a finish here") { timer.addSplit(raceID: raceID, time: time) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func suggestions(_ result: LineScan.Result, race: Race) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Boats it found (\(result.crossings.count))").font(.headline)
            if result.crossings.isEmpty {
                Text("None found. Rough water, glare, or a moving camera can hide them.")
                    .font(.footnote).foregroundColor(.secondary)
            }
            ForEach(Array(result.crossings.enumerated()), id: \.offset) { index, crossing in
                let time = raceTime(crossing.time, race)
                let nearest = race.splits.enumerated().min { abs($0.element - time) < abs($1.element - time) }
                HStack {
                    Text("\(index + 1).  \(formatPrecise(time))").font(.subheadline.monospacedDigit())
                    if let nearest {
                        Text(String(format: "%+.2f s vs #%d", nearest.element - time, nearest.offset + 1))
                            .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Show") { selected = crossing.time }
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

// MARK: - Names

/// The roster, one name per line, kept on the phone.
enum Roster {
    static func names(_ stored: String) -> [String] {
        stored.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

struct RosterView: View {
    @AppStorage("roster") private var stored = ""
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Add a name", text: $newName)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("\(Roster.names(stored).count) paddlers") {
                ForEach(Roster.names(stored), id: \.self) { name in
                    Text(name)
                }
                .onDelete { offsets in
                    var names = Roster.names(stored)
                    names.remove(atOffsets: offsets)
                    stored = names.joined(separator: "\n")
                }
            }
        }
        .navigationTitle("Roster")
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        var names = Roster.names(stored)
        if !names.contains(name) { names.append(name) }
        stored = names.joined(separator: "\n")
        newName = ""
    }
}

/// What to say for voice notes, with your own roster names as the examples.
struct VoiceNotesHelp: View {
    /// What the phone heard in the race on screen, if there is one.
    let heard: String?
    @AppStorage("roster") private var stored = ""

    var body: some View {
        let roster = Roster.names(stored)
        let one = roster.first.flatMap { VoiceNotes.words($0).first?.capitalized } ?? "Ava"
        let two = roster.dropFirst().first.flatMap { VoiceNotes.words($0).first?.capitalized } ?? "Ben"
        List {
            Section {
                row("\"Race three\"", "Titles the race Race 3. \"Heat two\" works the same way.")
                row("\"\(one)\"", "Puts \(one) in the race. Only names on your roster count; a first name is enough unless two paddlers share it, then say the whole name.")
                row("\"Add Marcus\"", "Puts in someone who is not on your roster.")
                row("\"Scratch \(one)\"", "Takes \(one) back out.")
            } header: {
                Text("What to say")
            } footer: {
                Text("Start the race first, then talk normally with the phone near you. All in one go works: \"Race three. \(one), \(two). Add Marcus.\" The title and names show beside the microphone under the clock within a second or two. Everything else you say is ignored.")
            }
            Section {
                if roster.isEmpty {
                    Text("Your roster is empty, so no names can be picked up yet (except with \"add\").")
                        .foregroundColor(.orange)
                } else {
                    Text(roster.joined(separator: ", ")).font(.subheadline)
                }
                NavigationLink("Edit the roster") { RosterView() }
            } header: {
                Text("Names it listens for (\(roster.count))")
            } footer: {
                Text("The phone sometimes spells a name its own way. Close spellings are matched (Declan for Declyn). If one never matches, look at what it wrote below and add that spelling to the roster too.")
            }
            if let heard {
                Section("What it heard this race") {
                    Text(heard.isEmpty ? "Nothing yet." : heard).font(.subheadline)
                }
            }
        }
        .navigationTitle("Voice notes")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ say: String, _ does: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(say).font(.headline)
            Text(does).font(.subheadline).foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct NameRacesList: View {
    @ObservedObject var timer: RaceTimer

    var body: some View {
        let races = allRaces(timer).filter { !$0.splits.isEmpty }
        List(races) { race in
            NavigationLink {
                NameFinishersView(timer: timer, raceID: race.id)
            } label: {
                VStack(alignment: .leading) {
                    Text(raceTitle(race)).font(.headline)
                    let named = (race.names ?? []).filter { !$0.isEmpty }.count
                    Text("\(named) of \(race.splits.count) named").font(.subheadline).foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Name the finishers")
    }
}

/// Tap names in the order they finished; each fills the next unnamed finish.
struct NameFinishersView: View {
    @ObservedObject var timer: RaceTimer
    let raceID: UUID
    @AppStorage("roster") private var stored = ""
    @State private var selected = 0

    var body: some View {
        if let race = timer.race(id: raceID) {
            let names = padded(race)
            VStack(spacing: 0) {
                List {
                    ForEach(Array(race.splits.enumerated()), id: \.offset) { index, time in
                        HStack {
                            Text("\(index + 1)").font(.headline).frame(width: 30, alignment: .leading)
                            Text(formatTime(time)).font(.system(.title3, design: .monospaced).weight(.semibold))
                            if index > 0 {
                                let gap = centiseconds(time) - centiseconds(race.splits[index - 1])
                                Text(String(format: "+%d.%02d", gap / 100, gap % 100))
                                    .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(names[index].isEmpty ? "—" : names[index])
                                .font(.headline)
                                .foregroundColor(names[index].isEmpty ? .secondary : .primary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selected = index }
                        .listRowBackground(selected == index ? Color.orange.opacity(0.2) : Color.clear)
                        .swipeActions {
                            Button("Clear") { set(race, index, "") }.tint(.gray)
                        }
                    }
                }
                .listStyle(.plain)

                VStack(alignment: .leading, spacing: 8) {
                    Text(selected < race.splits.count ? "Name for #\(selected + 1):" : "All named.")
                        .font(.subheadline.weight(.semibold))
                    if let racers = race.racers, !racers.isEmpty {
                        Text("Heard in this race (shown first): " + racers.joined(separator: ", "))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    if Roster.names(stored).isEmpty {
                        NavigationLink("Add names to the roster first") { RosterView() }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                        ForEach(rosterOrder(race), id: \.self) { name in
                            let used = names.contains(name)
                            Button {
                                guard selected < race.splits.count else { return }
                                set(race, selected, name)
                                // On to the next finish without a name.
                                let next = padded(timer.race(id: raceID) ?? race).enumerated()
                                    .first { $0.offset > selected && $0.element.isEmpty }?.offset
                                selected = next ?? race.splits.count
                            } label: {
                                Text(name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(used ? Color.gray.opacity(0.15) : Color.accentColor.opacity(0.18))
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle(raceTitle(race))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: results(race, names))
                }
            }
            .onAppear {
                selected = names.firstIndex(where: \.isEmpty) ?? race.splits.count
            }
        } else {
            Text("This race was deleted.").foregroundColor(.secondary)
        }
    }

    /// The roster with the names heard during this race first.
    private func rosterOrder(_ race: Race) -> [String] {
        let roster = Roster.names(stored)
        let heard = (race.racers ?? []).filter(roster.contains)
        return heard + roster.filter { !heard.contains($0) }
    }

    private func padded(_ race: Race) -> [String] {
        let names = race.names ?? []
        return (0..<race.splits.count).map { $0 < names.count ? names[$0] : "" }
    }

    private func set(_ race: Race, _ index: Int, _ name: String) {
        var names = padded(race)
        names[index] = name
        timer.setNames(raceID: raceID, names: names)
    }

    private func results(_ race: Race, _ names: [String]) -> String {
        let lines = race.splits.enumerated().map { index, time -> String in
            var line = "\(index + 1). \(names[index].isEmpty ? "?" : names[index])  \(formatTime(time))"
            if index > 0 {
                let gap = centiseconds(time) - centiseconds(race.splits[index - 1])
                line += String(format: " (+%d.%02d)", gap / 100, gap % 100)
            }
            return line
        }
        return ([raceTitle(race)] + lines).joined(separator: "\n")
    }
}

// MARK: - Stats

/// How close hand timing is to where finishes and starts end up after checking against video and radio.
struct StatsView: View {
    @ObservedObject var timer: RaceTimer

    var body: some View {
        let races = allRaces(timer)
        let finishMoves = Self.finishMoves(races)
        let startLags = races.compactMap { race -> Double? in
            guard let tap = race.tapInSound, let go = race.goSoundOffset else { return nil }
            return tap - go
        }
        List {
            Section {
                summary(finishMoves, title: "Finish taps vs the video",
                        late: "late", early: "early",
                        empty: "No finishes moved in video review yet (races from this version on).")
            } footer: {
                Text("Each finish you moved in video review, compared with where you first tapped it. Late means your tap came after the bow crossed.")
            }
            Section {
                summary(startLags, title: "START taps vs the radio GO",
                        late: "after the GO", early: "before the GO",
                        empty: "No races yet where you tapped START and the radio GO was heard.")
            } footer: {
                Text("Your hand START compared with the start of the word \"go\" on the radio.")
            }
            let manual = races.compactMap { $0.startAdjust }.filter { $0 != 0 }
            if !manual.isEmpty {
                Section("Starts adjusted by hand") {
                    summary(manual, title: "Hand adjustments", late: "added", early: "taken off", empty: "")
                }
            }
        }
        .navigationTitle("Timing stats")
    }

    /// Finishes whose time was changed after STOP: final minus the original tap (negative = tap was late).
    static func finishMoves(_ races: [Race]) -> [Double] {
        races.flatMap { $0.tapOffsets.compactMap { $0 } }.filter { abs($0) > 0.0005 }
    }

    @ViewBuilder
    private func summary(_ values: [Double], title: String, late: String, early: String, empty: String) -> some View {
        if values.isEmpty {
            Text(empty).foregroundColor(.secondary)
        } else {
            let sorted = values.sorted()
            let mean = values.reduce(0, +) / Double(values.count)
            let median = sorted[sorted.count / 2]
            let spread = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(String(format: "On average %.2f s %@ (%d)", abs(mean), mean >= 0 ? late : early, values.count))
                    .font(.title3.weight(.semibold).monospacedDigit())
                Text(String(format: "Middle value %+.2f s · typical spread ±%.2f s", median, spread))
                    .font(.subheadline.monospacedDigit())
                Text(String(format: "Range %+.2f to %+.2f s", sorted.first!, sorted.last!))
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
        }
    }
}
