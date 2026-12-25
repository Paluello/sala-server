/// A language a film can be asked for in. Jellyfin writes the file's languages with three letters, Sala-server wants two.
public struct AudioLanguage: Sendable, Equatable, Identifiable {
    /// "it"
    public let code: String
    /// "italiano", as it reads in the middle of a sentence.
    public let name: String
    let tags: Set<String>

    public var id: String { code }

    public static let all = [
        AudioLanguage(code: "it", name: "italiano", tags: ["it", "ita"]),
        AudioLanguage(code: "en", name: "inglese", tags: ["en", "eng"]),
        AudioLanguage(code: "fr", name: "francese", tags: ["fr", "fre", "fra"]),
        AudioLanguage(code: "de", name: "tedesco", tags: ["de", "ger", "deu"]),
        AudioLanguage(code: "es", name: "spagnolo", tags: ["es", "spa"]),
        AudioLanguage(code: "ja", name: "giapponese", tags: ["ja", "jpn"]),
    ]

    /// The languages a film does not have yet.
    public static func missing(from audio: [MediaStream]) -> [AudioLanguage] {
        let have = Set(audio.compactMap { $0.language?.lowercased().split(separator: "-").first.map(String.init) })
        return all.filter { $0.tags.isDisjoint(with: have) }
    }
}
