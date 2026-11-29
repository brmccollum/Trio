import SwiftUI
import WidgetKit

// Display only. Reads the snapshot the watch app wrote to the watch's app-group defaults.
// Every drawing decision goes through `WatchComplicationDisplay` (stale rule: 15 minutes).
// The family views are in `TrioWatchComplicationViews.swift`.

// MARK: - Timeline Entry

struct TrioWatchComplicationEntry: TimelineEntry {
    let date: Date
    let display: WatchComplicationDisplay

    init(date: Date, snapshot: WatchComplicationSnapshot?) {
        self.date = date
        display = WatchComplicationDisplay(snapshot: snapshot, at: date)
    }
}

// MARK: - Provider

struct TrioWatchComplicationProvider: TimelineProvider {
    private func storedSnapshot() -> WatchComplicationSnapshot? {
        WatchComplicationStore.read(from: WatchComplicationStore.sharedDefaults())
    }

    func placeholder(in _: Context) -> TrioWatchComplicationEntry {
        TrioWatchComplicationEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (TrioWatchComplicationEntry) -> Void) {
        let now = Date()
        // The gallery preview shows a sample; a real face shows only what is stored.
        let snapshot = context.isPreview ? (storedSnapshot() ?? Self.gallerySample(now: now)) : storedSnapshot()
        completion(TrioWatchComplicationEntry(date: now, snapshot: snapshot))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<TrioWatchComplicationEntry>) -> Void) {
        let now = Date()
        let snapshot = storedSnapshot()
        let dates = WatchComplicationTimeline.dates(readingDate: snapshot?.readingDate, now: now)
        let entries = dates.map { TrioWatchComplicationEntry(date: $0, snapshot: snapshot) }
        let reload = WatchComplicationTimeline.reloadDate(afterLastEntry: dates.last ?? now, now: now)
        completion(Timeline(entries: entries, policy: .after(reload)))
    }

    static func gallerySample(now: Date) -> WatchComplicationSnapshot? {
        WatchComplicationSnapshot.make(
            glucose: "112",
            trend: "Flat",
            delta: "+2",
            units: "mg/dL",
            readingDate: now.addingTimeInterval(-120),
            offworld: false
        )
    }
}

// MARK: - Views

/// Displayed View Wrapper
struct TrioWatchComplicationEntryView: View {
    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.widgetRenderingMode) private var renderingMode

    var entry: TrioWatchComplicationEntry

    var body: some View {
        let display = entry.display
        let colors = ComplicationColors(display: display, fullColor: renderingMode == .fullColor)
        Group {
            switch widgetFamily {
            case .accessoryCircular:
                TrioAccessoryCircularView(display: display, colors: colors)
            case .accessoryRectangular:
                TrioAccessoryRectangularView(display: display, colors: colors)
            case .accessoryInline:
                Text(display.line)
            #if os(watchOS)
                case .accessoryCorner:
                    TrioAccessoryCornerView(display: display, colors: colors)
            #endif
            default:
                Image("ComplicationIcon")
                    .widgetAccentable()
            }
        }
        .widgetBackground(backgroundView: Color.clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(display.hasData ? "Glucose \(display.line)" : "Trio"))
    }
}

// MARK: - Widget Configuration

@main struct TrioWatchComplication: Widget {
    let kind: String = WatchComplicationStore.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: TrioWatchComplicationProvider()) { entry in
            TrioWatchComplicationEntryView(entry: entry)
        }
        .configurationDisplayName("Trio")
        .description("Current glucose, trend and the age of the reading")
        .supportedFamilies(supportedFamilies)
    }

    private var supportedFamilies: [WidgetFamily] {
        #if os(watchOS)
            return [.accessoryCorner, .accessoryCircular, .accessoryInline, .accessoryRectangular]
        #else
            return [.accessoryCircular, .accessoryInline, .accessoryRectangular]
        #endif
    }
}

extension View {
    func widgetBackground(backgroundView: some View) -> some View {
        if #available(watchOS 10.0, iOSApplicationExtension 17.0, iOS 17.0, *) {
            return containerBackground(for: .widget) {
                backgroundView
            }
        } else {
            return background(backgroundView)
        }
    }
}

// MARK: - Previews (debug builds only)

#if DEBUG
    private enum ComplicationPreviewData {
        static let now = Date()

        static func entry(
            minutesOld: Double,
            offworld: Bool = false,
            trend: String = "FortyFiveUp"
        ) -> TrioWatchComplicationEntry {
            TrioWatchComplicationEntry(
                date: now,
                snapshot: WatchComplicationSnapshot.make(
                    glucose: "112",
                    trend: trend,
                    delta: "+4",
                    units: "mg/dL",
                    readingDate: now.addingTimeInterval(-minutesOld * 60),
                    offworld: offworld
                )
            )
        }

        static let empty = TrioWatchComplicationEntry(date: now, snapshot: nil)
    }

    #Preview("Circular", as: .accessoryCircular) {
        TrioWatchComplication()
    } timeline: {
        ComplicationPreviewData.entry(minutesOld: 3)
        ComplicationPreviewData.entry(minutesOld: 3, offworld: true)
        ComplicationPreviewData.entry(minutesOld: 17)
        ComplicationPreviewData.empty
    }

    #Preview("Corner", as: .accessoryCorner) {
        TrioWatchComplication()
    } timeline: {
        ComplicationPreviewData.entry(minutesOld: 3)
        ComplicationPreviewData.entry(minutesOld: 17)
    }

    #Preview("Inline", as: .accessoryInline) {
        TrioWatchComplication()
    } timeline: {
        ComplicationPreviewData.entry(minutesOld: 3)
        ComplicationPreviewData.entry(minutesOld: 17)
    }

    #Preview("Rectangular", as: .accessoryRectangular) {
        TrioWatchComplication()
    } timeline: {
        ComplicationPreviewData.entry(minutesOld: 3)
        ComplicationPreviewData.entry(minutesOld: 3, offworld: true)
        ComplicationPreviewData.entry(minutesOld: 17)
        ComplicationPreviewData.empty
    }
#endif
