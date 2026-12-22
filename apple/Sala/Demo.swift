import Foundation
import SalaKit
import SwiftUI
import UIKit

/// Demo mode for screenshots: `-SalaDemo` opens the app with an invented library and no server.
/// `-SalaDemoRoute home|all|movie|settings|login` picks the screen, `-SalaDemoWall left|right` a wall of the hall, `-SalaDemoLandscape` turns the iPad.
enum Demo {
    static let arguments = ProcessInfo.processInfo.arguments
    static let isOn = arguments.contains("-SalaDemo")
    static var route: String { value(after: "-SalaDemoRoute") ?? "home" }
    static var landscape: Bool { arguments.contains("-SalaDemoLandscape") }

    static func value(after flag: String) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// Opens the player at once, for screenshots of its controls: `-SalaDemoRoute player`.
    static var plays: Bool { route == "player" }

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
            item["MediaSources"] = [["Id": f.id + "-src", "Container": f.container, "MediaStreams": streams]]
        }
        return item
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
                let found: [[String: Any]] = Demo.catalog.filter { term.isEmpty || $0.1.lowercased().contains(String(term.prefix(3))) }.map(Demo.catalogJSON)
                body = ["results": found] as [String: Any]
            } else if path.hasSuffix("/catalog/trending") {
                body = ["results": Demo.catalog.map(Demo.catalogJSON)] as [String: Any]
            } else if path.contains("/movies/"), let id = Int(url.lastPathComponent), let c = Demo.catalog.first(where: { $0.0 == id }) {
                var movie = Demo.catalogJSON(c)
                movie["runtimeMinutes"] = 112
                movie["genres"] = ["Dramma", "Mistero"]
                let copy: [String: Any] = ["jellyfinId": "f01", "name": c.1, "year": c.2, "width": 3840]
                if c.4 { movie["inLibrary"] = copy } else { movie["inLibrary"] = NSNull() }
                body = movie
            } else if path.hasSuffix("/requests") {
                let created: [String: Any] = ["created": true, "request": Demo.requests[0]]
                let list: [String: Any] = ["requests": Demo.requests]
                body = request.httpMethod == "POST" ? created : list
            } else if let id = Int(url.lastPathComponent), var r = Demo.requests.first(where: { $0["id"] as? Int == id }) {
                let copies: [[String: Any]] = [
                    ["id": 11, "title": "Faro.Rosso.2022.1080p.BluRay.x264", "sizeBytes": 9_800_000_000, "seeders": 41, "score": 61,
                     "autoOk": false, "resolution": "1080p", "codec": "x264", "audioName": "Inglese",
                     "reasons": ["1080p", "Blu-ray", "41 persone lo condividono"], "problems": ["Audio solo in inglese"]],
                    ["id": 12, "title": "Faro.Rosso.2022.2160p.WEB-DL.HEVC", "sizeBytes": 18_300_000_000, "seeders": 12, "score": 58,
                     "autoOk": false, "resolution": "2160p", "codec": "HEVC", "hdr": true, "audioName": "Inglese",
                     "reasons": ["4K HDR", "12 persone lo condividono"], "problems": ["Audio solo in inglese", "File grande"]],
                ]
                r["copies"] = copies
                body = r
            }
        } else if path.hasSuffix("/Items/Resume") {
            let items = Demo.films.filter { $0.resume > 0 }.map { Demo.movieJSON($0, full: false) }
            body = ["Items": items, "TotalRecordCount": items.count]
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
                    Text(title).font(.title(24)).multilineTextAlignment(.center).foregroundStyle(Theme.ink).padding(10).minimumScaleFactor(0.5)
                }
        }
    }
}

extension Demo {
    static func picture(_ title: String, wide: Bool) -> UIImage? {
        let slug = title.lowercased().split { !$0.isASCII || !$0.isLetter }.joined(separator: "-")
        return UIImage(named: "demo-\(slug)-\(wide ? "wide" : "poster").jpg")
    }
}

extension AppModel {
    @MainActor static func applyDemoOrientation() {
        guard Demo.isOn, Demo.landscape else { return }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            if UIDevice.current.userInterfaceIdiom == .pad { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in } }
        }
    }
}
