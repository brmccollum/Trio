import AVFoundation

/// Cuts a race video down to the finishes, so back-to-back races don't fill the phone.
///
/// The frames are copied as they are (no re-encoding), so a cut takes a second or two and loses no
/// quality. A cut has to begin on a key frame, so a little more than the asked-for seconds is kept.
enum VideoTrim {
    /// Seconds kept before the first finish and after the last.
    static let margin = 2.5

    /// What to keep for a race: from `margin` before its first finish to `margin` after its last.
    /// `start` and the result are on whatever clock the caller uses; nil when there are no finishes.
    static func window(start: Double, finishes: [Double]) -> ClosedRange<Double>? {
        guard let first = finishes.min(), let last = finishes.max() else { return nil }
        return (start + first - margin)...(start + last + margin)
    }

    /// Copies the part of `source` between `from` and `to` (seconds after its first frame) into `output`.
    /// Returns how many seconds after the source's first frame the new video's first frame is, or nil
    /// if nothing was written (the cut would save little, or the file could not be read or written).
    static func cut(source: URL, from: Double, to: Double, output: URL) async -> Double? {
        let asset = AVURLAsset(url: source)
        guard to > from,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (transform, formats) = try? await track.load(.preferredTransform, .formatDescriptions),
              let format = formats.first else { return nil }
        let metadata = (try? await asset.load(.metadata)) ?? []

        // First pass: every frame's time and whether a cut can begin on it, without decoding pictures.
        var times: [CMTime] = []
        var keys: [Bool] = []
        guard read(asset, track, { sample in
            times.append(CMSampleBufferGetPresentationTimeStamp(sample))
            keys.append(isKeyFrame(sample))
            return true
        }), let first = times.min() else { return nil }

        let wantStart = first.seconds + from, wantEnd = first.seconds + to
        // Frames are stored in decode order. Begin on the last key frame at or before the wanted start,
        // and end just before the first key frame after the wanted end.
        var begin = 0
        for i in times.indices where keys[i] && times[i].seconds <= wantStart { begin = i }
        var end = times.count
        for i in times.indices where i > begin && keys[i] && times[i].seconds > wantEnd {
            end = i
            break
        }
        // Not worth rewriting the file to save a sliver.
        guard Double(end - begin) < Double(times.count) * 0.9 else { return nil }
        let startTime = times[begin]

        try? FileManager.default.removeItem(at: output)
        guard let writer = try? AVAssetWriter(outputURL: output, fileType: .mov) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        input.transform = transform
        input.mediaTimeScale = 240_000
        writer.movieTimeScale = 240_000
        writer.metadata = metadata
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: startTime)

        var index = 0
        var failed = false
        let finished = read(asset, track) { sample in
            defer { index += 1 }
            if index < begin { return true }
            if index >= end { return false }
            // A frame shown before the key frame leans on frames that were cut away.
            if CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(sample), startTime) < 0 { return true }
            while !input.isReadyForMoreMediaData {
                if writer.status != .writing { failed = true; return false }
                usleep(2_000)
            }
            if !input.append(sample) { failed = true; return false }
            return true
        }
        guard finished, !failed else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            return nil
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            return nil
        }
        // Race videos stay out of iCloud backups.
        var url = output
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return startTime.seconds - first.seconds
    }

    /// Hands each stored frame to `each`, in the order they are stored, until it returns false.
    /// Returns false if the file could not be read to the point asked for.
    private static func read(_ asset: AVAsset, _ track: AVAssetTrack, _ each: (CMSampleBuffer) -> Bool) -> Bool {
        guard let reader = try? AVAssetReader(asset: asset) else { return false }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        guard reader.startReading() else { return false }
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            if !each(sample) {
                reader.cancelReading()
                return true
            }
        }
        return reader.status == .completed
    }

    private static func isKeyFrame(_ sample: CMSampleBuffer) -> Bool {
        guard let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
              let attachments = all.first else { return true }
        return !(attachments[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
    }
}
