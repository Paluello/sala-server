import Foundation
import SalaKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Demo mode for screenshots: `-SalaDemo` opens the app with an invented library and no server.
/// `-SalaDemoRoute home|all|movie|settings|login|connection|pair` picks the screen, `-SalaDemoWall left|right` a wall of the hall.
enum Demo {
    static let arguments = ProcessInfo.processInfo.arguments
    static let isOn = arguments.contains("-SalaDemo")
    static var route: String { value(after: "-SalaDemoRoute") ?? "home" }

    static func value(after flag: String) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// Pretends to be outside, connected through the bridge: `-SalaDemoAway`.
    static let isAway = arguments.contains("-SalaDemoAway")

    /// Opens the player at once, for screenshots of its controls: `-SalaDemoRoute player`.
    static var plays: Bool { route == "player" }
    /// A real video to play in demo mode, to try VLC without a server: `-SalaDemoFile /path/film.mp4`.
    static let file = value(after: "-SalaDemoFile").map { URL(filePath: $0) }

    static let session = JellyfinSession(baseURL: URL(string: "http://demo.invalid:8899")!, serverId: "demo",
                                         userId: "demo", userName: "mattia", accessToken: "demo")

    static let serverSession = SalaServerSession(baseURL: URL(string: "http://demo.invalid:8585")!, token: "demo", userName: "mattia", isAdmin: true)

    /// Films to find on the pretend Sala-server.
    static let catalog: [(Int, String, Int, String, Bool)] = [
        (101, "Il faro sul confine", 2025, "Un guardiano del faro ospita per una notte tre sconosciuti che dicono di venire dal mare.", false),
        (102, "La notte dei fari", 2024, "Su un'isola dove i fari si spengono uno alla volta…", true),
        (103, "Fari nella nebbia", 2019, "Una pilota di traghetti deve attraversare lo stretto senza strumenti.", false),
        (104, "Il fabbricante di fari", 2016, "La storia vera, ma inventata, dell'ultimo artigiano di lenti per fari.", false),
        (105, "Faro rosso", 2022, "Un giallo in un porto del nord, tra pescatori e contrabbandieri.", false),
        (106, "Luci sul porto", 2021, "Una festa di paese, una notte d'estate e una barca che non torna.", false),
    ]

    static func catalogJSON(_ c: (Int, String, Int, String, Bool)) -> [String: Any] {
        ["tmdbId": c.0, "title": c.1, "originalTitle": c.1, "year": c.2, "overview": c.3, "inLibrary": c.4]
    }

    static let requests: [[String: Any]] = [
        ["id": 4, "tmdbId": 101, "title": "Il faro sul confine", "year": 2025, "state": "downloading", "group": "coming",
         "progress": 0.63, "downloadRate": 8_400_000, "peers": 38, "sizeBytes": 14_200_000_000, "replaces": false],
        ["id": 3, "tmdbId": 105, "title": "Faro rosso", "year": 2022, "state": "needs_pick", "group": "choose",
         "message": "Nessuna copia ha l'audio in italiano: scegli tu.", "progress": 0, "replaces": false],
        ["id": 2, "tmdbId": 103, "title": "Fari nella nebbia", "year": 2019, "state": "searching", "group": "coming", "progress": 0, "replaces": false],
        ["id": 1, "tmdbId": 106, "title": "Luci sul porto", "year": 2021, "state": "ready", "group": "ready", "progress": 1, "replaces": false],
        ["id": 5, "tmdbId": 201, "title": "Il porto di vetro", "year": 2023, "state": "downloading", "group": "coming", "progress": 0.4,
         "downloadRate": 5_100_000, "peers": 22, "sizeBytes": 9_600_000_000, "replaces": false, "kind": "season", "season": 3,
         "label": "Stagione 3", "episodeCount": 4, "episodesReady": 1, "episodesMissing": 0, "canRetry": false],
    ]

    struct Film {
        let id: String, title: String, year: Int, minutes: Int, genres: [String], rating: String, score: Double
        let overview: String, resume: Double, container: String, video: String, width: Int, audio: [String], subs: [String]
    }

    // Invented films: no real titles, no real artwork.
    static let films: [Film] = [
        Film(id: "f01", title: "La notte dei fari", year: 2024, minutes: 118, genres: ["Dramma", "Mistero"], rating: "T", score: 7.6,
             overview: "Su un'isola dove i fari si spengono uno alla volta, una guardiana in pensione torna in servizio per capire chi li sta fermando e perché nessuno in paese vuole parlarne.",
             resume: 0.42, container: "mkv", video: "hevc", width: 3840, audio: ["Italiano EAC3 5.1", "Inglese TrueHD 7.1"], subs: ["Italiano", "Inglese (PGS)"]),
        Film(id: "f02", title: "Vento di marzo", year: 2023, minutes: 102, genres: ["Commedia"], rating: "T", score: 6.9,
             overview: "Tre fratelli che non si parlano da anni devono vendere la casa di famiglia in una settimana.",
             resume: 0.18, container: "mp4", video: "h264", width: 1920, audio: ["Italiano AAC 5.1"], subs: []),
        Film(id: "f03", title: "Orbita bassa", year: 2025, minutes: 134, genres: ["Fantascienza", "Avventura"], rating: "12", score: 8.1,
             overview: "Una stazione orbitale perde il contatto con la Terra. L'equipaggio ha novanta minuti per decidere se fidarsi del messaggio che arriva da sotto.",
             resume: 0, container: "mkv", video: "hevc", width: 3840, audio: ["Inglese DTS-HD MA 7.1", "Italiano AC3 5.1"], subs: ["Italiano", "Inglese"]),
        Film(id: "f04", title: "Il giardino d'inverno", year: 2022, minutes: 96, genres: ["Romantico"], rating: "T", score: 7.0,
             overview: "Un botanico e una restauratrice si contendono la stessa serra abbandonata.", resume: 0, container: "mp4", video: "h264", width: 1920, audio: ["Italiano AAC 2.0"], subs: []),
        Film(id: "f05", title: "Sotto la cenere", year: 2021, minutes: 127, genres: ["Thriller"], rating: "14", score: 7.3,
             overview: "Un'indagine su un incendio in una fabbrica chiusa riapre un caso di vent'anni prima.", resume: 0.71, container: "mkv", video: "h264", width: 1920, audio: ["Italiano DTS 5.1"], subs: ["Italiano (PGS)"]),
        Film(id: "f06", title: "Ultimo treno per Nord", year: 2020, minutes: 109, genres: ["Avventura"], rating: "T", score: 6.8,
             overview: "Un capotreno e una bambina attraversano il paese su un treno che non doveva più partire.", resume: 0, container: "mkv", video: "hevc", width: 1920, audio: ["Italiano EAC3 5.1"], subs: []),
        Film(id: "f07", title: "Carta bianca", year: 2024, minutes: 91, genres: ["Commedia"], rating: "T", score: 6.4,
             overview: "Uno scrittore senza idee affitta la propria vita a uno sconosciuto per un mese.", resume: 0, container: "mp4", video: "hevc", width: 3840, audio: ["Italiano EAC3 5.1"], subs: []),
        Film(id: "f08", title: "Le maree", year: 2019, minutes: 141, genres: ["Dramma"], rating: "T", score: 7.9,
             overview: "Tre generazioni di pescatori in un porto che il mare sta lentamente cambiando.", resume: 0, container: "mkv", video: "h264", width: 1920, audio: ["Italiano AC3 5.1"], subs: ["Inglese"]),
        Film(id: "f09", title: "Segnale debole", year: 2025, minutes: 99, genres: ["Horror"], rating: "18", score: 6.2,
             overview: "Una radio amatoriale capta ogni notte la stessa voce, che sembra sapere cosa succederà domani.", resume: 0, container: "mkv", video: "hevc", width: 3840, audio: ["Inglese TrueHD 7.1"], subs: ["Italiano"]),
        Film(id: "f10", title: "Due estati", year: 2018, minutes: 112, genres: ["Romantico", "Dramma"], rating: "T", score: 7.1,
             overview: "La stessa spiaggia, due estati a dieci anni di distanza.", resume: 0, container: "mp4", video: "h264", width: 1920, audio: ["Italiano AAC 5.1"], subs: []),
        Film(id: "f11", title: "Montagna di vetro", year: 2023, minutes: 125, genres: ["Avventura", "Dramma"], rating: "T", score: 7.7,
             overview: "Una guida alpina accompagna un cliente misterioso su una via che nessuno sale da trent'anni.", resume: 0, container: "mkv", video: "hevc", width: 3840, audio: ["Italiano EAC3 5.1", "Inglese EAC3 5.1"], subs: ["Italiano", "Inglese"]),
        Film(id: "f12", title: "Il custode", year: 2017, minutes: 104, genres: ["Mistero"], rating: "14", score: 6.7,
             overview: "Il custode di un museo di notte scopre che qualcuno sposta un quadro ogni sera.", resume: 0, container: "mkv", video: "h264", width: 1920, audio: ["Italiano AC3 5.1"], subs: []),
        Film(id: "f13", title: "Rumore bianco", year: 2022, minutes: 97, genres: ["Thriller"], rating: "14", score: 6.6,
             overview: "Una tecnica del suono sente in una registrazione qualcosa che non dovrebbe esserci.", resume: 0, container: "mp4", video: "h264", width: 1920, audio: ["Italiano AAC 5.1"], subs: []),
        Film(id: "f14", title: "Gli ultimi fuochi", year: 2021, minutes: 138, genres: ["Storico"], rating: "T", score: 7.4,
             overview: "L'ultima estate di una famiglia di fuochisti prima della chiusura della fonderia.", resume: 0, container: "mkv", video: "hevc", width: 1920, audio: ["Italiano DTS 5.1"], subs: ["Italiano (PGS)"]),
        Film(id: "f15", title: "Cielo a pezzi", year: 2024, minutes: 108, genres: ["Animazione"], rating: "T", score: 7.8,
             overview: "Una bambina rimette insieme il cielo della sua città, un pezzo alla volta.", resume: 0, container: "mp4", video: "hevc", width: 3840, audio: ["Italiano EAC3 5.1"], subs: []),
        Film(id: "f16", title: "Linea d'ombra", year: 2020, minutes: 116, genres: ["Guerra", "Dramma"], rating: "14", score: 7.2,
             overview: "Una giovane ufficiale deve riportare a casa un convoglio lungo un confine che cambia ogni giorno.", resume: 0, container: "mkv", video: "h264", width: 1920, audio: ["Italiano AC3 5.1", "Inglese DTS 5.1"], subs: ["Italiano"]),
    ]

    static func movieJSON(_ f: Film, full: Bool) -> [String: Any] {
        let ticks = Int64(f.minutes) * 60 * Ticks.perSecond
        var item: [String: Any] = [
            "Id": f.id, "Name": f.title, "ProductionYear": f.year, "RunTimeTicks": ticks, "Overview": f.overview,
            "Genres": f.genres, "OfficialRating": f.rating, "CommunityRating": f.score,
            "ImageTags": ["Primary": "demo"], "BackdropImageTags": ["demo"],
            "UserData": ["PlaybackPositionTicks": Int64(Double(ticks) * f.resume), "Played": false],
        ]
        if full {
            var streams: [[String: Any]] = [["Index": 0, "Type": "Video", "Codec": f.video, "Width": f.width, "Height": f.width * 9 / 16,
                                              "VideoRangeType": f.width > 3000 ? "HDR10" : "SDR"]]
            for (i, a) in f.audio.enumerated() {
                let codec = a.split(separator: " ").dropFirst().first.map { String($0).lowercased() } ?? "aac"
                streams.append(["Index": 1 + i, "Type": "Audio", "Codec": codec, "DisplayTitle": a, "Language": a.hasPrefix("Ita") ? "ita" : "eng",
                                "Channels": a.hasSuffix("7.1") ? 8 : a.hasSuffix("2.0") ? 2 : 6])
            }
            for (i, s) in f.subs.enumerated() {
                streams.append(["Index": 10 + i, "Type": "Subtitle", "Codec": s.contains("PGS") ? "PGSSUB" : "subrip", "DisplayTitle": s, "Language": s.hasPrefix("Ita") ? "ita" : "eng"])
            }
            item["ProviderIds"] = ["Tmdb": String(900 + (Int(f.id.dropFirst()) ?? 0))]
            item["MediaSources"] = [["Id": f.id + "-src", "Container": f.container, "MediaStreams": streams]]
        }
        return item
    }
}

// MARK: - Invented series

extension Demo {
    struct Show {
        let id: String, title: String, year: Int, genres: [String], overview: String, continuing: Bool
        /// Episodes per season.
        let seasons: [Int]
        /// Season and episode reached: the ones before are seen, this one is halfway (0 = not started).
        let reached: (Int, Int, Double)
    }

    static let shows: [Show] = [
        Show(id: "s01", title: "Il porto di vetro", year: 2023, genres: ["Dramma", "Mistero"],
             overview: "In un porto del nord le navi tornano senza equipaggio. Una capitaneria di cinque persone prova a capire cosa succede al largo.",
             continuing: true, seasons: [8, 8, 6], reached: (2, 5, 0.35)),
        Show(id: "s02", title: "Linea notturna", year: 2021, genres: ["Thriller"],
             overview: "Un autobus notturno attraversa la città sempre alla stessa ora. Chi sale non scende mai dove pensa.",
             continuing: false, seasons: [10, 10], reached: (1, 7, 0)),
        Show(id: "s03", title: "Casa Albera", year: 2024, genres: ["Commedia"],
             overview: "Quattro coinquilini e un palazzo che si rifiuta di essere ristrutturato.",
             continuing: true, seasons: [6], reached: (0, 0, 0)),
    ]

    static let episodeTitles = ["Bassa marea", "Il faro spento", "Nebbia", "Carico perso", "La cassa", "Il registro", "Correnti",
                                "Approdo", "Fuori rotta", "Ultima chiamata"]

    static func seen(_ show: Show, _ season: Int, _ episode: Int) -> Bool {
        (season, episode) < (show.reached.0, show.reached.1)
    }

    static func episodeJSON(_ show: Show, _ season: Int, _ number: Int, full: Bool) -> [String: Any] {
        let ticks = Int64(52 * 60) * Ticks.perSecond
        let halfway = (season, number) == (show.reached.0, show.reached.1) ? show.reached.2 : 0
        var item: [String: Any] = [
            "Id": "\(show.id)-\(season)-\(number)", "Name": episodeTitles[(number - 1 + season) % episodeTitles.count], "Type": "Episode",
            "SeriesId": show.id, "SeriesName": show.title, "SeasonId": "\(show.id)-\(season)", "ParentIndexNumber": season,
            "IndexNumber": number, "RunTimeTicks": ticks, "SeriesPrimaryImageTag": "demo", "ImageTags": ["Primary": "demo"],
            "ParentBackdropItemId": show.id, "ParentBackdropImageTags": ["demo"],
            "Overview": "Episodio \(number) della stagione \(season): la capitaneria segue una traccia che porta più lontano del previsto.",
            "UserData": ["PlaybackPositionTicks": Int64(Double(ticks) * halfway), "Played": seen(show, season, number),
                         "LastPlayedDate": halfway > 0 ? "2026-12-20T21:00:00Z" as Any : NSNull() as Any] as [String: Any],
        ]
        if full {
            let streams: [[String: Any]] = [
                ["Index": 0, "Type": "Video", "Codec": "hevc", "Width": 1920, "Height": 1080],
                ["Index": 1, "Type": "Audio", "Codec": "eac3", "DisplayTitle": "Italiano EAC3 5.1", "Language": "ita", "Channels": 6],
                ["Index": 2, "Type": "Subtitle", "Codec": "subrip", "DisplayTitle": "Italiano", "Language": "ita"]]
            let source: [String: Any] = ["Id": "\(show.id)-\(season)-\(number)-src", "Container": "mkv", "MediaStreams": streams]
            item["MediaSources"] = [source]
        }
        return item
    }

    static func showJSON(_ show: Show) -> [String: Any] {
        let total = show.seasons.reduce(0, +)
        let seenCount = show.seasons.enumerated().reduce(0) { sum, s in
            sum + (1...s.element).filter { seen(show, s.offset + 1, $0) }.count
        }
        return ["Id": show.id, "Name": show.title, "Type": "Series", "ProductionYear": show.year, "Genres": show.genres,
                "Overview": show.overview, "Status": show.continuing ? "Continuing" : "Ended", "ChildCount": show.seasons.count,
                "ImageTags": ["Primary": "demo"], "BackdropImageTags": ["demo"],
                "UserData": ["UnplayedItemCount": total - seenCount, "Played": seenCount == total]]
    }

    static func episodes(_ show: Show, season: Int?) -> [[String: Any]] {
        show.seasons.enumerated().flatMap { s, count in
            (season == nil || season == s + 1) ? (1...count).map { episodeJSON(show, s + 1, $0, full: true) } : []
        }
    }

    /// The same series on the pretend Sala-server.
    static let catalogShows: [(Int, String, Int, String)] = [
        (201, "Il porto di vetro", 2023, "In un porto del nord le navi tornano senza equipaggio."),
        (202, "Fari del nord", 2025, "Sei guardiani, sei fari, un inverno senza navi."),
    ]

    static func catalogShowJSON(_ c: (Int, String, Int, String)) -> [String: Any] {
        ["kind": "tv", "tmdbId": c.0, "title": c.1, "originalTitle": c.1, "year": c.2, "overview": c.3]
    }

    static func seriesPage(_ c: (Int, String, Int, String)) -> [String: Any] {
        let owned = c.0 == 201
        let seasons: [[String: Any]] = [
            ["season": 1, "name": "Stagione 1", "episodeCount": 8, "airDate": "2023-03-01", "inLibrary": owned ? 8 : 0, "aired": true, "request": NSNull()],
            ["season": 2, "name": "Stagione 2", "episodeCount": 8, "airDate": "2024-03-01", "inLibrary": owned ? 8 : 0, "aired": true, "request": NSNull()],
            ["season": 3, "name": "Stagione 3", "episodeCount": 10, "airDate": "2025-10-01", "inLibrary": owned ? 6 : 0, "aired": true,
             "request": owned ? (["id": 5, "state": "downloading", "progress": 0.4] as [String: Any]) as Any : NSNull() as Any],
            ["season": 4, "name": "Stagione 4", "episodeCount": 0, "airDate": NSNull(), "inLibrary": 0, "aired": false, "request": NSNull()],
        ]
        var page = catalogShowJSON(c)
        page["genres"] = ["Dramma", "Mistero"]
        page["inProduction"] = true
        page["seriesEnabled"] = true
        page["seasons"] = seasons
        page["inLibrary"] = owned ? (["jellyfinId": "s01", "name": c.1, "year": c.2] as [String: Any]) as Any : NSNull() as Any
        return page
    }

    static func seasonPage(_ id: Int, _ season: Int) -> [String: Any] {
        let have = id == 201 ? (season == 3 ? 6 : 8) : 0
        let count = season == 3 ? 10 : 8
        let episodes: [[String: Any]] = (1...count).map { n in
            let state = n <= have ? "inLibrary" : (id == 201 && season == 3 && n <= 8 ? "coming" : (season == 3 && n > 8 ? "notAired" : "missing"))
            return ["episode": n, "title": episodeTitles[(n - 1 + season) % episodeTitles.count], "airDate": state == "notAired" ? NSNull() as Any : "2025-10-\(String(format: "%02d", n))" as Any,
                    "overview": "", "stillUrl": NSNull(), "runtimeMinutes": 52, "state": state]
        }
        return ["tmdbId": id, "title": catalogShows.first { $0.0 == id }?.1 ?? "", "season": season, "episodes": episodes, "request": NSNull()]
    }
}

/// Answers the Jellyfin calls the app makes with the invented library.
struct DemoTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let path = url.path
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func q(_ name: String) -> String? { query.first { $0.name == name }?.value }

        var body: Any = [:]
        if path.contains("/api/v1/") {
            if path.hasSuffix("/health") {
                body = ["name": "Sala-server", "version": "1.1.0", "apiVersion": 1, "jellyfin": "ok", "catalog": "ok",
                        "sources": 3, "setupNeeded": false, "vpn": "ok"] as [String: Any]
            } else if path.hasSuffix("/catalog/search") {
                let term = (q("q") ?? "").lowercased()
                func hit(_ title: String) -> Bool { term.isEmpty || title.lowercased().contains(String(term.prefix(3))) }
                var found: [[String: Any]] = Demo.catalog.filter { hit($0.1) }.map(Demo.catalogJSON)
                if q("kind") == "all" { found += Demo.catalogShows.filter { hit($0.1) }.map(Demo.catalogShowJSON) }
                body = ["results": found] as [String: Any]
            } else if path.hasSuffix("/catalog/trending") {
                body = ["results": q("kind") == "tv" ? Demo.catalogShows.map(Demo.catalogShowJSON) : Demo.catalog.map(Demo.catalogJSON)] as [String: Any]
            } else if path.contains("/series/"), path.contains("/seasons/"), let n = Int(url.lastPathComponent),
                      let id = Int(url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent) {
                body = Demo.seasonPage(id, n)
            } else if path.contains("/series/"), let id = Int(url.lastPathComponent), let c = Demo.catalogShows.first(where: { $0.0 == id }) {
                body = Demo.seriesPage(c)
            } else if path.contains("/movies/"), let id = Int(url.lastPathComponent), let c = Demo.catalog.first(where: { $0.0 == id }) {
                var movie = Demo.catalogJSON(c)
                movie["runtimeMinutes"] = 112
                movie["genres"] = ["Dramma", "Mistero"]
                let copy: [String: Any] = ["jellyfinId": "f01", "name": c.1, "year": c.2, "width": 3840]
                if c.4 { movie["inLibrary"] = copy } else { movie["inLibrary"] = NSNull() }
                body = movie
            } else if path.hasSuffix("/requests") {
                let created: [String: Any] = ["created": true, "request": Demo.requests[0], "requests": [Demo.requests.last!]]
                let list: [String: Any] = ["requests": Demo.requests]
                body = request.httpMethod == "POST" ? created : list
            } else if let id = Int(url.lastPathComponent), var r = Demo.requests.first(where: { $0["id"] as? Int == id }) {
                let copies: [[String: Any]] = [
                    ["id": 11, "title": "Faro.Rosso.2022.1080p.BluRay.x264", "sizeBytes": 9_800_000_000, "seeders": 41, "score": 61,
                     "autoOk": false, "resolution": 1080, "codec": "x264", "audioName": "Inglese",
                     "reasons": ["1080p", "Blu-ray", "41 persone lo condividono"], "problems": ["Audio solo in inglese"]],
                    ["id": 12, "title": "Faro.Rosso.2022.2160p.WEB-DL.HEVC", "sizeBytes": 18_300_000_000, "seeders": 12, "score": 58,
                     "autoOk": false, "resolution": 2160, "codec": "HEVC", "hdr": true, "audioName": "Inglese",
                     "reasons": ["4K HDR", "12 persone lo condividono"], "problems": ["Audio solo in inglese", "File grande"]],
                ]
                r["copies"] = copies
                body = r
            }
        } else if path.hasSuffix("/Items/Resume") {
            var items = Demo.films.filter { $0.resume > 0 }.map { Demo.movieJSON($0, full: false) }
            if q("IncludeItemTypes")?.contains("Episode") == true {
                items.insert(Demo.episodeJSON(Demo.shows[0], 2, 5, full: false), at: 1)
            }
            body = ["Items": items, "TotalRecordCount": items.count]
        } else if path.hasSuffix("/Shows/NextUp") {
            let items = [Demo.episodeJSON(Demo.shows[1], 1, 7, full: false)]
            body = ["Items": items, "TotalRecordCount": items.count]
        } else if path.hasSuffix("/Seasons"), let show = Demo.shows.first(where: { path.contains("/Shows/\($0.id)/") }) {
            let items: [[String: Any]] = show.seasons.enumerated().map { i, count in
                ["Id": "\(show.id)-\(i + 1)", "Name": "Stagione \(i + 1)", "Type": "Season", "IndexNumber": i + 1, "ChildCount": count,
                 "SeriesId": show.id, "SeriesName": show.title]
            }
            body = ["Items": items, "TotalRecordCount": items.count]
        } else if path.hasSuffix("/Episodes"), let show = Demo.shows.first(where: { path.contains("/Shows/\($0.id)/") }) {
            let season = q("seasonId").flatMap { $0.split(separator: "-").last.flatMap { Int($0) } }
            let items = Demo.episodes(show, season: season)
            body = ["Items": items, "TotalRecordCount": items.count]
        } else if path.hasSuffix("/Items"), q("IncludeItemTypes") == "Series" {
            var shows = Demo.shows
            if let search = q("SearchTerm")?.lowercased(), !search.isEmpty { shows = shows.filter { $0.title.lowercased().contains(search) } }
            if q("IsPlayed") == "false" { shows = shows.filter { $0.id != "s03" } }
            body = ["Items": shows.map(Demo.showJSON), "TotalRecordCount": shows.count]
        } else if let show = Demo.shows.first(where: { path.hasSuffix("/Items/\($0.id)") }) {
            body = Demo.showJSON(show)
        } else if let show = Demo.shows.first(where: { path.contains("/Items/\($0.id)-") }) {
            let parts = url.lastPathComponent.split(separator: "-").compactMap { Int($0) }
            body = Demo.episodeJSON(show, parts.first ?? 1, parts.last ?? 1, full: true)
        } else if path.hasSuffix("/Items/Latest") {
            body = ["f03", "f15", "f08", "f06", "f09", "f11", "f04"].compactMap { id in Demo.films.first { $0.id == id } }.map { Demo.movieJSON($0, full: false) }
        } else if path.hasSuffix("/Items") {
            var films = Demo.films
            if let search = q("SearchTerm")?.lowercased(), !search.isEmpty { films = films.filter { $0.title.lowercased().contains(search) } }
            if let genre = q("Genres") { films = films.filter { $0.genres.contains(genre) } }
            if q("Filters") == "IsResumable" { films = films.filter { $0.resume > 0 } }
            if q("Is4K") == "true" { films = films.filter { $0.width > 3000 } }
            films.sort { $0.title < $1.title }
            body = ["Items": films.map { Demo.movieJSON($0, full: false) }, "TotalRecordCount": films.count]
        } else if let film = Demo.films.first(where: { path.hasSuffix("/Items/\($0.id)") }) {
            body = Demo.movieJSON(film, full: true)
        } else if path.hasSuffix("/Genres") {
            body = ["Items": Set(Demo.films.flatMap(\.genres)).sorted().map { ["Name": $0] }]
        } else if path.hasSuffix("System/Info/Public") {
            body = ["ServerName": "Casa", "Version": "10.10.7", "Id": "demo"]
        }
        let data = try JSONSerialization.data(withJSONObject: body)
        return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// Invented artwork for demo films, drawn for the prototype. Only Debug builds carry the pictures.
struct DemoArt: View {
    let title: String

    var body: some View {
        if let image = Demo.picture(title, wide: false) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            LinearGradient(colors: [Color(red: 0.32, green: 0.12, blue: 0.14), Color(red: 0.09, green: 0.04, blue: 0.05)], startPoint: .top, endPoint: .bottom)
                .overlay {
                    Text(title).font(.headline).multilineTextAlignment(.center).foregroundStyle(.white).padding(10).minimumScaleFactor(0.5)
                }
        }
    }
}

extension Demo {
    /// The invented series borrow the pictures of invented films that look the part.
    static let seriesArt = ["il-porto-di-vetro": "luci-sul-porto", "linea-notturna": "ultimo-treno-per-nord",
                            "casa-albera": "il-giardino-d-inverno", "fari-del-nord": "fari-nella-nebbia"]

    static func picture(_ title: String, wide: Bool) -> UIImage? {
        var slug = title.lowercased().split { !$0.isASCII || !$0.isLetter }.joined(separator: "-")
        if let borrowed = seriesArt[slug] {
            // The borrowed posters carry the film's title: a series uses the wide picture, cut to the poster's shape.
            return UIImage(named: "demo-\(borrowed)-wide.jpg")
        }
        return UIImage(named: "demo-\(slug)-\(wide ? "wide" : "poster").jpg")
    }
}
