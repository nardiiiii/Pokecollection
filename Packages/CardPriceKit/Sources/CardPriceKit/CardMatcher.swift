import Foundation

/// Testo letto dallo scanner su una carta.
public struct ScannedCard: Sendable, Hashable {
    /// Nome come stampato (es. "Charizard VMAX", "Glurak", "Dracaufeu").
    public var name: String?
    /// Numero di collezione (es. "020", "TG05", "SWSH020").
    public var number: String?
    /// Totale stampato dopo la barra (es. "189" da "020/189").
    public var total: String?
    /// Lingua dedotta dalle parole della carta (PS → it, HP → en, KP → de, PV → fr...).
    public var language: String?
    /// Sigla del set stampata sulle carte recenti (es. "PRE" da "PRE IT").
    public var setCode: String?
    /// Altre letture possibili (meno votate) di numero e nome.
    public var alternativeNumbers: [Number] = []
    public var alternativeNames: [String] = []
    public var alternativeSetCodes: [String] = []

    public struct Number: Sendable, Hashable {
        public var number: String
        public var total: String?
    }

    public init(name: String? = nil, number: String? = nil, total: String? = nil, language: String? = nil,
                setCode: String? = nil) {
        self.setCode = setCode
        self.name = name
        self.number = number
        self.total = total
        self.language = language
    }

    public var isEmpty: Bool { (name ?? "").isEmpty && (number ?? "").isEmpty }
}

/// Trova nel catalogo le carte che corrispondono al testo letto.
/// Il numero "020/189" è il dato più affidabile: il totale identifica il set, il numero la carta;
/// il nome (anche letto male) serve solo a ordinare i candidati.
public struct CardMatcher: Sendable {
    public struct Match: Sendable, Hashable, Identifiable {
        public var card: CardSummary
        /// 0...1: quanto siamo sicuri.
        public var confidence: Double
        public var setName: String?
        public var id: String { card.id }

        public init(card: CardSummary, confidence: Double, setName: String?) {
            self.card = card
            self.confidence = confidence
            self.setName = setName
        }
    }

    let client: TCGdexClient
    let catalogLanguage: CatalogLanguage

    public init(client: TCGdexClient = TCGdexClient(), catalogLanguage: CatalogLanguage) {
        self.client = client
        self.catalogLanguage = catalogLanguage
    }

    public func matches(for scan: ScannedCard) async -> [Match] {
        // Carte cinesi: percorso separato (catalogo cinese tradizionale + CardTrader nell'app).
        if let language = scan.language, language.hasPrefix("zh") {
            return language == "zh-cn" ? [] : await traditionalChineseMatches(scan)
        }
        var best: [String: Match] = [:]
        // Lettura principale + alternative (penalizzate un po').
        var readings = [ScannedCard.Number]()
        if let number = scan.number, !number.isEmpty { readings.append(.init(number: number, total: scan.total)) }
        readings += scan.alternativeNumbers
        for (index, reading) in readings.prefix(3).enumerated() {
            var variant = scan
            variant.number = reading.number
            variant.total = reading.total
            for var match in await numberMatches(scan: variant, number: reading.number) {
                match.confidence *= index == 0 ? 1 : 0.85
                if (best[match.id]?.confidence ?? -1) < match.confidence { best[match.id] = match }
            }
        }
        var results = best.values.sorted { $0.confidence > $1.confidence }
        // Nessun candidato affidabile col numero: ricerca per nome.
        if results.first.map({ $0.confidence < 0.5 }) ?? true, let name = scan.name, name.count >= 3 {
            let byName = (try? await client.smartSearch(name, language: catalogLanguage)) ?? []
            let known = Set(results.map(\.id))
            results += byName.prefix(30).filter { !known.contains($0.id) }.map { card in
                Match(card: card, confidence: 0.3 * Self.similarity(name, card.name), setName: nil)
            }
        }
        return results.sorted { $0.confidence > $1.confidence }.prefix(24).map { $0 }
    }

    private func numberMatches(scan: ScannedCard, number: String) async -> [Match] {
        let wanted = CardTraderClient.trimNumber(number)
        let total = scan.total.map(CardTraderClient.trimNumber)
        async let english = cards(localId: wanted, language: .en)
        async let localized = catalogLanguage == .en ? [] : cards(localId: wanted, language: catalogLanguage)
        async let japanese = scan.language == "ja" || scan.language == nil ? cards(localId: wanted, language: .ja) : []
        async let setList = (try? await client.sets(language: catalogLanguage)) ?? []
        async let japaneseSets: [SetSummary] = scan.language == "ja" || scan.language == nil ? japaneseSetList() : []
        // Nomi nella lingua della carta (es. "Nachtara" su una carta tedesca) per confrontare il nome letto.
        let scanLanguage = scan.language.flatMap(CatalogLanguage.init(rawValue:))
        async let printedLanguage = scanLanguage.map { $0 != .en && $0 != catalogLanguage && $0 != .ja } == true
            ? cards(localId: wanted, language: scanLanguage!) : []
        let code = scan.setCode
        async let codeSetID: String? = code == nil ? nil : setID(forCode: code!)

        let localizedNames = Dictionary((await localized).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sets = Dictionary((await setList).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let jaSets = Dictionary((await japaneseSets).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let printedNames = Dictionary((await printedLanguage).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let codeSet = await codeSetID

        var matches: [Match] = []
        func consider(_ card: CardSummary, set: SetSummary?, names: [String]) {
            guard CardTraderClient.trimNumber(card.localId) == wanted, !TCGdexClient.isDigitalOnly(id: card.id) else { return }
            var score = 0.0
            let codeMatches = codeSet != nil && Self.setID(of: card.id) == codeSet
            if codeMatches { score += 0.55 }
            if codeMatches {
                // Sigla del set già certa: il totale (spesso letto male) non serve.
            } else if let total {
                let official = set?.cardCount?.official.map(String.init)
                if official == total { score += 0.55 }
                else if let official, let o = Int(official), let t = Int(total), abs(o - t) <= 2 { score += 0.2 }
                else { score -= 0.2 }
            } else {
                score += 0.15
            }
            let readNames = ([scan.name].compactMap { $0 } + scan.alternativeNames).filter { !$0.isEmpty }
            if !readNames.isEmpty {
                score += 0.45 * (readNames.flatMap { read in names.map { Self.similarity(read, $0) } }.max() ?? 0)
            }
            matches.append(Match(card: card, confidence: max(0, min(1, score)), setName: set?.name))
        }

        for card in await english {
            let setID = Self.setID(of: card.id)
            let local = localizedNames[card.id]
            let shown = CardSummary(id: card.id, localId: card.localId, name: local?.name ?? card.name,
                                    imageBase: local?.imageBase ?? card.imageBase)
            consider(shown, set: sets[setID], names: [card.name, local?.name, printedNames[card.id]].compactMap { $0 })
        }
        let englishIDs = Set((await english).map(\.id))
        for card in localizedNames.values where !englishIDs.contains(card.id) {
            consider(card, set: sets[Self.setID(of: card.id)], names: [card.name])
        }
        for card in await japanese {
            var ja = card
            ja.origin = "ja"
            consider(ja, set: jaSets[Self.setID(of: card.id)], names: [card.name])
        }
        // Ristampe Classic Collection: sulla carta c'è il numero originale (es. Gengar 94/102).
        if let total {
            for subset in ClassicCollections.all {
                for (localId, printed) in subset.printedNumbers {
                    let parts = printed.split(separator: "/").map { CardTraderClient.trimNumber(String($0)) }
                    guard parts.count == 2, parts[0] == wanted, parts[1] == total else { continue }
                    let id = "\(subset.subsetID)-\(localId)"
                    if let card = try? await client.card(id: id, language: catalogLanguage) {
                        let summary = CardSummary(id: id, localId: localId, name: card.name, imageBase: card.image,
                                                  externalImage: card.tcgplayerImageURL(large: false)?.absoluteString)
                        let nameScore = scan.name.map { Self.similarity($0, card.name) } ?? 0.5
                        matches.append(Match(card: summary, confidence: min(1, 0.55 + 0.45 * nameScore),
                                             setName: subset.parentNames[catalogLanguage.rawValue] ?? subset.parentNames["en"]))
                    }
                }
            }
        }
        return matches
    }

    /// Carte cinesi tradizionali (Taiwan/Hong Kong): catalogo TCGdex "zh-tw", stessi set e numeri del Giappone.
    private func traditionalChineseMatches(_ scan: ScannedCard) async -> [Match] {
        guard let number = scan.number else { return [] }
        let wanted = CardTraderClient.trimNumber(number)
        async let found = cards(localId: wanted, languageCode: "zh-tw")
        async let setList = rawSets(languageCode: "zh-tw")
        let sets = Dictionary((await setList).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var matches: [Match] = []
        for card in await found where CardTraderClient.trimNumber(card.localId) == wanted {
            let setID = Self.setID(of: card.id)
            var score = 0.0
            if let code = scan.setCode, code.lowercased() == setID.lowercased() { score += 0.5 }
            if let total = scan.total, let official = sets[setID]?.cardCount?.official {
                score += String(official) == CardTraderClient.trimNumber(total) ? 0.35 : -0.15
            }
            if let name = scan.name { score += 0.35 * Self.similarity(name, card.name) }
            var summary = card
            summary.origin = "zh-tw"
            matches.append(Match(card: summary, confidence: max(0, min(1, score)), setName: sets[setID]?.name))
        }
        return matches.sorted { $0.confidence > $1.confidence }.prefix(12).map { $0 }
    }

    private func rawSets(languageCode: String) async -> [SetSummary] {
        let url = client.baseURL.appending(path: "\(languageCode)/sets")
        guard let (data, _) = try? await client.session.data(from: url) else { return [] }
        return (try? JSONDecoder().decode([SetSummary].self, from: data)) ?? []
    }

    private func cards(localId: String, language: CatalogLanguage) async -> [CardSummary] {
        await cards(localId: localId, languageCode: language.rawValue)
    }

    private func cards(localId: String, languageCode: String) async -> [CardSummary] {
        // Il filtro TCGdex è "contiene": 25 trova anche 025, 125, 250... poi filtriamo noi.
        let url = client.baseURL.appending(path: "\(languageCode)/cards")
            .appending(queryItems: [URLQueryItem(name: "localId", value: localId)])
        guard let (data, _) = try? await client.session.data(from: url),
              let raw = try? JSONDecoder().decode([Raw].self, from: data) else { return [] }
        return raw.map { CardSummary(id: $0.id, localId: $0.localId, name: $0.name, imageBase: $0.image) }
    }

    /// Set dalla sigla ufficiale ("PRE" → sv08.5).
    private func setID(forCode code: String) async -> String? {
        let url = client.baseURL.appending(path: "en/sets")
            .appending(queryItems: [URLQueryItem(name: "abbreviation.official", value: "eq:\(code)")])
        guard let (data, _) = try? await client.session.data(from: url),
              let sets = try? JSONDecoder().decode([SetSummary].self, from: data), sets.count == 1 else { return nil }
        return sets[0].id
    }

    private func japaneseSetList() async -> [SetSummary] {
        let url = client.baseURL.appending(path: "ja/sets")
        guard let (data, _) = try? await client.session.data(from: url) else { return [] }
        return (try? JSONDecoder().decode([SetSummary].self, from: data)) ?? []
    }

    private struct Raw: Decodable { var id: String; var localId: String; var name: String; var image: String? }

    static func setID(of cardID: String) -> String {
        guard let dash = cardID.lastIndex(of: "-") else { return cardID }
        return String(cardID[..<dash])
    }

    /// Somiglianza 0...1 tra due nomi (tollerante agli errori di lettura: "Charizarb" ≈ "Charizard").
    public static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(CardTraderClient.normalize(a)), y = Array(CardTraderClient.normalize(b))
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        // Il nome letto può contenere solo una parte (es. "Charizard" di "Charizard VMAX").
        if y.starts(with: x) || x.starts(with: y) {
            return 0.85 + 0.15 * Double(min(x.count, y.count)) / Double(max(x.count, y.count))
        }
        var previous = Array(0...y.count)
        for i in 1...x.count {
            var current = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return max(0, 1 - Double(previous[y.count]) / Double(max(x.count, y.count)))
    }
}
