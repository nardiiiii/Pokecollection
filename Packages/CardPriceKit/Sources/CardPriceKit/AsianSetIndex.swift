import Foundation

/// Set dei cataloghi TCGdex giapponese ("ja") e cinese tradizionale ("zh-tw"), caricati una volta per sessione.
///
/// Serve per due cose:
/// - le foto: l'elenco di TCGdex spesso dice "nessuna immagine" anche quando la foto esiste sul suo archivio
///   (`assets.tcgdex.net/<lingua>/<serie>/<set>/<numero>`); per costruire l'indirizzo serve la serie del set;
/// - riconoscere le espansioni giapponesi/cinesi di CardTrader dalla sigla (es. "sv2a" = "SV2a").
public actor AsianSetIndex {
    public static let shared = AsianSetIndex()

    public struct SetInfo: Sendable, Hashable {
        /// Id esatto del set su TCGdex (es. "SV2a").
        public var id: String
        public var name: String
        public var serie: String
        public var language: String
        /// Carte "ufficiali" (numero dopo la barra); nil se TCGdex non lo indica (es. promo).
        public var official: Int?
        /// Tutte le carte del set secondo TCGdex (anche segrete); 0 se il set è vuoto.
        public var total: Int = 0
        /// Posizione della serie (dalla più vecchia) e del set nella serie, come li elenca TCGdex.
        public var serieOrder: Int = 0
        public var setOrder: Int = 0
    }

    /// Nomi delle serie (nella lingua del catalogo) per id, es. "SV" → "ポケモンカードゲーム スカーレット&バイオレット".
    public private(set) var serieNames: [String: [String: String]] = [:]

    private let baseURL = URL(string: "https://api.tcgdex.net/v2")!
    private var sets: [String: [String: SetInfo]] = [:]          // lingua → sigla minuscola → set
    private var loading: [String: Task<(sets: [String: SetInfo], serieNames: [String: String]), Never>] = [:]
    private var checkedImages: [String: Bool] = [:]

    public init() {}

    /// Sigle CardTrader (minuscole) di tutti i set giapponesi.
    public func japaneseCardTraderCodes() async -> Set<String> {
        Set(await sets(language: "ja").keys.map(Self.cardTraderCode(forSetID:)))
    }

    /// Tutti i set di una lingua ("ja" o "zh-tw"), per sigla minuscola.
    public func sets(language: String) async -> [String: SetInfo] {
        if let cached = sets[language], !cached.isEmpty { return cached }
        if let task = loading[language] { return await task.value.sets }
        let task = Task { [baseURL] in await Self.download(language: language, baseURL: baseURL) }
        loading[language] = task
        let result = await task.value
        loading[language] = nil
        if !result.sets.isEmpty {
            sets[language] = result.sets
            serieNames[language] = result.serieNames
        }
        return result.sets
    }

    /// Sigla CardTrader dei set giapponesi che su CardTrader ne hanno una diversa (id TCGdex minuscolo → sigla CardTrader).
    /// I set giapponesi più vecchi senza numero sulle carte (PMCG, neo) non si possono abbinare.
    public static let cardTraderCodes: [String: String] = [
        "e1": "ec1", "e2": "ec2", "e3": "ec3", "e4": "ec4", "e5": "ec5", "vs1": "pvs", "web1": "pwe",
        "adv1": "exp", "adv2": "mod", "adv3": "roh", "adv4": "mvsa", "adv5": "uns",
        "pcg1": "fol", "pcg2": "cbs", "pcg3": "rgsb", "pcg4": "gsso", "pcg5": "mif", "pcg6": "hrt",
        "pcg7": "hof", "pcg8": "mic", "pcg9": "odffe", "pcg10": "wcp", "l1a": "l1", "l1b": "l1ss",
        "bw1a": "bw1b", "bw3a": "bw3", "bw3b": "hab", "bw5a": "bw5b", "bw6a": "bw6", "bw8a": "bw8b",
        "xy1a": "xy1", "xy1b": "xy1y", "xy5a": "xy5", "xy5b": "xy5t", "xy8a": "xy8", "xy8b": "xy8r",
        "xy11a": "xy11f", "xy11b": "xy11", "cp6": "ep20", "sm1p": "sm1plus", "sm2p": "sm2plus", "sm3p": "sm3",
        "sm4p": "sm4", "sm5p": "sm5plus", "s5i": "s5l", "s3a": "ls3", "m-p": "mp-promo",
    ]
    static let tcgdexCodes: [String: String] = Dictionary(cardTraderCodes.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })

    /// Sigla CardTrader di un set TCGdex ("SV2a" → "sv2a", "E1" → "ec1").
    public static func cardTraderCode(forSetID id: String) -> String {
        cardTraderCodes[id.lowercased()] ?? id.lowercased()
    }

    /// Set giapponese (o, se manca, cinese tradizionale) con questa sigla TCGdex o CardTrader, senza badare alle maiuscole.
    public func set(code: String) async -> SetInfo? {
        let key = Self.tcgdexCodes[code.lowercased()] ?? code.lowercased()
        if let ja = await sets(language: "ja")[key] { return ja }
        return await sets(language: "zh-tw")[key]
    }

    /// Indirizzo base della foto TCGdex di una carta giapponese/cinese (da completare con "/low.png" o "/high.png"),
    /// solo se la foto esiste davvero (controllata una volta e ricordata).
    public func verifiedImageBase(cardID: String, localId: String, language: String) async -> String? {
        let setCode = Self.setCode(cardID: cardID, localId: localId)
        guard let info = await sets(language: language)[setCode.lowercased()] else { return nil }
        let base = "https://assets.tcgdex.net/\(language)/\(info.serie)/\(info.id)/\(localId)"
        if let known = checkedImages[base] { return known ? base : nil }
        guard let url = URL(string: base + "/low.png") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "HEAD"
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }   // rete assente: riprova la prossima volta
        let exists = http.statusCode == 200
        checkedImages[base] = exists
        return exists ? base : nil
    }

    /// "SV2a-006" → "SV2a", "SV-P-001" → "SV-P".
    public static func setCode(cardID: String, localId: String) -> String {
        if cardID.hasSuffix("-" + localId) { return String(cardID.dropLast(localId.count + 1)) }
        return cardID.split(separator: "-").dropLast().joined(separator: "-")
    }

    private static func download(language: String, baseURL: URL) async -> (sets: [String: SetInfo], serieNames: [String: String]) {
        struct Serie: Decodable { var id: String; var name: String? }
        struct SerieDetails: Decodable {
            var id: String
            var sets: [Item]
            struct Item: Decodable {
                var id: String
                var name: String
                var cardCount: TCGdexCard.SetInfo.CardCount?
            }
        }
        func get<T: Decodable>(_ url: URL) async -> T? {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
        guard let series: [Serie] = await get(baseURL.appending(path: "\(language)/series")) else { return ([:], [:]) }
        var result: [String: SetInfo] = [:]
        let serieOrder = Dictionary(series.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        await withTaskGroup(of: SerieDetails?.self) { group in
            for serie in series {
                group.addTask { await get(baseURL.appending(path: "\(language)/series/\(serie.id)")) }
            }
            for await details in group {
                guard let details else { continue }
                for (index, set) in details.sets.enumerated() {
                    let official = set.cardCount?.official.flatMap { $0 > 0 ? $0 : nil }
                    result[set.id.lowercased()] = SetInfo(id: set.id, name: set.name, serie: details.id,
                                                          language: language, official: official,
                                                          total: set.cardCount?.total ?? 0,
                                                          serieOrder: serieOrder[details.id] ?? 0, setOrder: index)
                }
            }
        }
        return (result, Dictionary(series.map { ($0.id, $0.name ?? $0.id) }, uniquingKeysWith: { a, _ in a }))
    }
}
