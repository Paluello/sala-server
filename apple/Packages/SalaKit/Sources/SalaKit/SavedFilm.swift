import Foundation

/// A film kept on the device, to watch without the network. Written as JSON next to its files.
public struct SavedFilm: Codable, Sendable, Identifiable, Equatable {
    public let movie: Movie
    /// The file as the player will find it here: a converted copy has one audio track and its subtitles beside it.
    public let source: MediaSource
    public let quality: StreamQuality
    public let fileName: String
    public var bytes: Int64
    public var finished: Bool
    /// Where the person is, and when they were there last. Sent to Jellyfin when it can be reached.
    public var position: Double
    public var watchedAt: Date?
    public var needsSync: Bool

    public var id: String { movie.id }

    public init(movie: Movie, source: MediaSource, quality: StreamQuality) {
        self.movie = movie
        self.source = source
        self.quality = quality
        self.fileName = "film." + (quality.isConverted ? "ts" : (source.container?.split(separator: ",").first.map(String.init) ?? "mkv"))
        self.bytes = 0
        self.finished = false
        self.position = movie.resumeSeconds
        self.watchedAt = nil
        self.needsSync = false
    }

    public static func subtitleName(_ stream: MediaStream) -> String { "sub-\(stream.index).\(JellyfinURLs.subtitleFormat(stream))" }

    /// The film with the position of this device in place of the one it had when it was saved.
    public var movieNow: Movie {
        let done = movie.durationSeconds > 0 && position >= movie.durationSeconds * 0.95
        return Movie(id: movie.id, name: movie.name, originalTitle: movie.originalTitle, productionYear: movie.productionYear,
                     runTimeTicks: movie.runTimeTicks, overview: movie.overview, genres: movie.genres, officialRating: movie.officialRating,
                     communityRating: movie.communityRating, imageTags: movie.imageTags, backdropImageTags: movie.backdropImageTags,
                     userData: UserData(playbackPositionTicks: done ? 0 : Ticks.from(seconds: position),
                                        played: done || (movie.userData?.played ?? false), isFavorite: movie.userData?.isFavorite),
                     mediaSources: [source])
    }

    /// Jellyfin wins only if the film was watched somewhere else after it was watched here.
    public func serverIsNewer(_ data: UserData?) -> Bool {
        guard let server = data?.lastPlayedDate.flatMap(JellyfinDate.parse) else { return false }
        guard let watchedAt else { return true }
        return server > watchedAt
    }
}

extension MediaSource {
    /// About how much room the film takes at a quality: exact for the original, an estimate for a conversion.
    public func expectedBytes(quality: StreamQuality, seconds: Double) -> Int64? {
        if !quality.isConverted { return size }
        let video = min(quality.videoBitrate, bitrate ?? .max)
        return Int64(Double(video + StreamQuality.audioBitrate) / 8 * seconds)
    }

    /// What is left of the tracks once Jellyfin has converted the film into one plain file.
    public func converted(audio: Int?) -> MediaSource {
        let kept = streams.compactMap { stream -> MediaStream? in
            switch stream.kind {
            case .audio: return stream.index == audio ? stream : nil
            case .subtitle: return stream.isTextSubtitle ? stream.besideTheFile : nil
            default: return stream
            }
        }
        return MediaSource(id: id, container: "ts", mediaStreams: kept)
    }
}

extension MediaStream {
    var besideTheFile: MediaStream {
        MediaStream(index: index, type: type, codec: codec, language: language, displayTitle: displayTitle, title: title,
                    isDefault: isDefault, isExternal: true)
    }
}

extension JellyfinURLs {
    /// The whole film as one file: the original, or a lighter copy Jellyfin makes while it is sent.
    public static func download(session: JellyfinSession, deviceId: String, itemId: String, source: MediaSource,
                                quality: StreamQuality, playSessionId: String, audioStreamIndex: Int?) -> URL {
        guard quality.isConverted else {
            return directStream(session: session, deviceId: deviceId, itemId: itemId, mediaSourceId: source.id, container: source.container)
        }
        var query: [(String, String)] = [
            ("DeviceId", deviceId), ("MediaSourceId", source.id), ("PlaySessionId", playSessionId), ("api_key", session.accessToken),
            ("VideoCodec", "h264"), ("AudioCodec", "aac"), ("VideoBitrate", String(quality.videoBitrate)),
            ("AudioBitrate", String(StreamQuality.audioBitrate)), ("MaxWidth", String(quality.maxWidth)),
            ("TranscodingMaxAudioChannels", "6"),
        ]
        if let audioStreamIndex { query.append(("AudioStreamIndex", String(audioStreamIndex))) }
        return build(session, "Videos/\(itemId)/stream.ts", query)
    }
}
