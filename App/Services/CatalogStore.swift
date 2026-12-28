import CardPriceKit
import Foundation
import Observation

/// Dati di catalogo condivisi tra Home, Set e Pokédex, caricati una volta per sessione.
@MainActor
@Observable
final class CatalogStore {
    var series: [SeriesGroup] = []
    var seriesError: String?
    private var loadedLanguage: CatalogLanguage?
    private var loadingSeries = false

    var species: [Species] = []
    private var loadingSpecies = false

    var allSets: [SetSummary] { series.flatMap(\.sets) }

    func set(id: String) -> SetSummary? { allSets.first { $0.id == id } }

    func loadSeries(language: CatalogLanguage, force: Bool = false) async {
        guard force || loadedLanguage != language || series.isEmpty, !loadingSeries else { return }
        loadingSeries = true
        defer { loadingSeries = false }
        do {
            series = try await TCGdexClient().seriesWithSets(language: language)
            loadedLanguage = language
            seriesError = nil
        } catch {
            seriesError = error.localizedDescription
        }
    }

    // MARK: - Set per lingua (Collezione › Espansioni)

    /// Lingue delle espansioni: ognuna ha il suo elenco di set.
    enum SetLanguage: String, CaseIterable, Identifiable, Hashable {
        case it, en, ja, zh
        var id: String { rawValue }
        var flag: String {
            switch self { case .it: "🇮🇹"; case .en: "🇬🇧"; case .ja: "🇯🇵"; case .zh: "🇨🇳" }
        }
        var name: String {
            switch self { case .it: "Italiano"; case .en: "Inglese"; case .ja: "Giapponese"; case .zh: "Cinese" }
        }
        /// La lingua di una carta della collezione appartiene a questo elenco?
        func matches(_ cardLanguage: String) -> Bool {
            switch self {
            case .it: cardLanguage == "it"
            case .en: cardLanguage == "en"
            case .ja: cardLanguage == "ja"
            case .zh: cardLanguage.hasPrefix("zh")
            }
        }
    }

    private(set) var seriesByLanguage: [SetLanguage: [SeriesGroup]] = [:]
    private(set) var seriesErrors: [SetLanguage: String] = [:]
    private var loadingLanguages: Set<SetLanguage> = []

    func series(for language: SetLanguage) -> [SeriesGroup] { seriesByLanguage[language] ?? [] }

    /// Nomi italiani delle serie giapponesi (TCGdex le chiama in giapponese).
    private static let japaneseSerieNames: [String: String] = [
        "PMCG": "Pocket Monsters Card Game", "neo": "Neo", "VS": "VS", "web": "Web", "e": "Serie e",
        "ADV": "ADV", "PCG": "PCG", "L": "LEGEND", "DP": "Diamante e Perla", "DPt": "Platino", "BW": "Nero e Bianco",
        "XY": "XY", "XYb": "XY BREAK", "SM": "Sole e Luna", "S": "Spada e Scudo",
        "SV": "Scarlatto e Violetto", "M": "MEGA",
    ]

    /// Serie giapponesi dalla più recente.
    private static let japaneseSerieRank = ["M", "SV", "S", "SM", "XYb", "XY", "BW", "L", "DPt", "DP", "PCG", "ADV", "e", "web", "VS", "neo", "PMCG"]

    func loadSeries(for language: SetLanguage, cardTrader: CardTraderCatalog?) async {
        guard series(for: language).isEmpty, !loadingLanguages.contains(language) else { return }
        loadingLanguages.insert(language)
        defer { loadingLanguages.remove(language) }
        let groups: [SeriesGroup]
        switch language {
        case .it, .en:
            do {
                var all = try await TCGdexClient().seriesWithSets(language: language == .it ? .it : .en)
                // In italiano solo i set usciti in Italia (quelli che il catalogo italiano conosce).
                if language == .it, let italian = await Self.setIDs(language: "it"), !italian.isEmpty {
                    all = all.compactMap { group in
                        let sets = group.sets.filter { italian.contains($0.id) }
                        return sets.isEmpty ? nil : SeriesGroup(id: group.id, name: group.name, logo: group.logo,
                                                                 releaseDate: group.releaseDate, sets: sets)
                    }
                }
                groups = all
            } catch {
                seriesErrors[language] = error.localizedDescription
                return
            }
        case .ja:
            groups = await japaneseSeries(cardTrader: cardTrader)
        case .zh:
            groups = await chineseSeries(cardTrader: cardTrader)
        }
        if groups.isEmpty {
            seriesErrors[language] = "Elenco dei set non disponibile: controlla la connessione."
        } else {
            seriesErrors[language] = nil
            seriesByLanguage[language] = groups
        }
    }

    private static func setIDs(language: String) async -> Set<String>? {
        struct Item: Decodable { var id: String }
        guard let url = URL(string: "https://api.tcgdex.net/v2/\(language)/sets"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return nil }
        return Set(items.map(\.id))
    }

    /// Set giapponesi per serie (dalla più recente): nomi inglesi di CardTrader quando ci sono, numero di carte
    /// dal più completo tra TCGdex e CardTrader.
    private func japaneseSeries(cardTrader: CardTraderCatalog?) async -> [SeriesGroup] {
        let sets = await AsianSetIndex.shared.sets(language: "ja")
        let ct = Dictionary((await cardTrader?.expansionSummaries() ?? []).map { ($0.code, $0) }, uniquingKeysWith: { a, _ in a })
        let names = await AsianSetIndex.shared.serieNames["ja"] ?? [:]
        // Le sigle "CS…" del catalogo giapponese sono in realtà set cinesi.
        let japanese = sets.values.filter { !$0.id.lowercased().hasPrefix("cs") }
        let bySerie = Dictionary(grouping: japanese, by: \.serie)
        return bySerie.map { serie, infos -> (Int, SeriesGroup) in
            let summaries = infos.sorted { $0.setOrder > $1.setOrder }.map { info -> SetSummary in
                let expansion = ct[AsianSetIndex.cardTraderCode(forSetID: info.id)]
                let total = max(info.total, info.official ?? 0, expansion?.cardCount ?? 0)
                return SetSummary(id: info.id, name: expansion?.name ?? info.name,
                                  cardCount: total > 0 ? .init(official: info.official ?? total, total: total) : nil)
            }
            let group = SeriesGroup(id: "ja-" + serie, name: Self.japaneseSerieNames[serie] ?? names[serie] ?? serie,
                                    logo: nil, releaseDate: "", sets: summaries)
            // Ordine di uscita (TCGdex elenca MEGA prima di Scarlatto e Violetto).
            let rank = Self.japaneseSerieRank.firstIndex(of: serie) ?? (1000 - (infos.first?.serieOrder ?? 0))
            return (rank, group)
        }
        .sorted { $0.0 < $1.0 }
        .map(\.1)
    }

    /// Cinese semplificato (dal catalogo completo) e tradizionale (TCGdex), due gruppi.
    private func chineseSeries(cardTrader: CardTraderCatalog?) async -> [SeriesGroup] {
        var groups: [SeriesGroup] = []
        let ct = await cardTrader?.expansionSummaries() ?? []
        let simplified = ct.filter { $0.isSimplifiedChinese && $0.cardCount > 0 }
            .sorted { $0.id > $1.id }
            .map { SetSummary(id: $0.code, name: $0.name, cardCount: .init(official: $0.cardCount, total: $0.cardCount)) }
        if !simplified.isEmpty {
            groups.append(SeriesGroup(id: "zh-cn", name: "Cinese semplificato", logo: nil, releaseDate: "", sets: simplified))
        }
        let byCode = Dictionary(ct.map { ($0.code, $0) }, uniquingKeysWith: { a, _ in a })
        let traditional = await AsianSetIndex.shared.sets(language: "zh-tw").values
            .sorted { ($0.serieOrder, $0.setOrder) > ($1.serieOrder, $1.setOrder) }
            .map { info -> SetSummary in
                let total = max(info.total, info.official ?? 0)
                return SetSummary(id: info.id, name: byCode[info.id.lowercased()]?.name ?? info.name,
                                  cardCount: total > 0 ? .init(official: info.official ?? total, total: total) : nil)
            }
        if !traditional.isEmpty {
            groups.append(SeriesGroup(id: "zh-tw", name: "Cinese tradizionale", logo: nil, releaseDate: "", sets: traditional))
        }
        return groups
    }

    /// Numero di carte dei set fuori dal catalogo principale (cinesi, giapponesi, solo CardTrader), una volta trovato.
    var extraCardCounts: [String: Int] = [:]
    private var loadingExtra: Set<String> = []

    /// Cerca quante carte ha un set che non è nel catalogo principale (CardTrader, poi catalogo giapponese/cinese).
    func loadExtraCount(setID: String, cardTrader: CardTraderCatalog?) async {
        guard extraCardCounts[setID] == nil, !loadingExtra.contains(setID), set(id: setID) == nil else { return }
        loadingExtra.insert(setID)
        defer { loadingExtra.remove(setID) }
        // Set giapponesi/cinesi: TCGdex e CardTrader insieme (spesso uno dei due è incompleto o vuoto).
        let ctCount = await cardTrader?.expansion(code: AsianSetIndex.cardTraderCode(forSetID: setID))?.cards.count ?? 0
        let asianCount = (try? await TCGdexClient().asianSet(id: setID)).map { $0.details.cards.count } ?? 0
        let count = max(ctCount, asianCount)
        if count > 0 { extraCardCounts[setID] = count }
    }

    /// Riassunto di un set qualsiasi: dal catalogo, oppure costruito con nome e numero di carte trovato.
    func summary(forSetID id: String, fallbackName: String) -> SetSummary {
        if let known = set(id: id) { return known }
        let count = extraCardCounts[id]
        return SetSummary(id: id, name: fallbackName, cardCount: count.map { .init(official: $0, total: $0) })
    }

    private var englishNames: [String: String]?

    /// Nome inglese di un set (per le ricerche di prezzo), caricato una volta.
    func englishSetName(for setID: String) async -> String? {
        if englishNames == nil {
            let sets = (try? await TCGdexClient().sets(language: .en)) ?? []
            englishNames = Dictionary(sets.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        }
        return englishNames?[setID]
    }

    /// Set del catalogo dal suo nome inglese (es. "Delta Reign" → "me06").
    func setID(forEnglishName name: String) async -> String? {
        _ = await englishSetName(for: "")
        guard let englishNames else { return nil }
        let normalize: (String) -> String = { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber } }
        let target = normalize(name)
        guard !target.isEmpty else { return nil }
        // 1. Nome identico (senza maiuscole, accenti e punteggiatura).
        if let exact = englishNames.first(where: { normalize($0.value) == target }) { return exact.key }
        // 2. Uno contiene l'altro (es. CardTrader "151" e TCGdex "Scarlet & Violet—151"): il più simile per lunghezza.
        let candidates = englishNames.filter { id, english in
            let n = normalize(english)
            return set(id: id) != nil && n.count >= 3 && (n.hasSuffix(target) || target.hasSuffix(n) || n.hasPrefix(target) || target.hasPrefix(n))
        }
        return candidates.min { abs(normalize($0.value).count - target.count) < abs(normalize($1.value).count - target.count) }?.key
    }

    /// Parole da cercare tra i sigillati CardTrader (nomi inglesi): "ETB Dominio Delta" → ["elite trainer box", "delta reign"].
    func sealedSearchWords(for query: String) async -> [String] {
        _ = await englishSetName(for: "")
        var text = " " + query.lowercased() + " "
        // Nomi italiani dei set → nomi inglesi (i più lunghi prima: "Scarlatto e Violetto" prima di "Violetto").
        for set in allSets.sorted(by: { $0.name.count > $1.name.count }) {
            let italian = set.name.lowercased()
            guard italian.count >= 3, text.contains(italian), let english = englishNames?[set.id] else { continue }
            text = text.replacingOccurrences(of: italian, with: " " + english.lowercased() + " ")
        }
        let synonyms: [String: String] = [
            "etb": "elite trainer box", "busta": "booster", "buste": "booster", "bustina": "booster",
            "bustine": "booster", "scatola": "box", "collezione": "collection", "mazzo": "deck",
            "display": "booster box", "blister": "blister", "latta": "tin", "premium": "premium",
        ]
        var words: [String] = []
        for word in text.split(separator: " ").map(String.init) where !word.isEmpty {
            if let mapped = synonyms[word] { words += mapped.split(separator: " ").map(String.init) } else { words.append(word) }
        }
        return words.filter { $0.count >= 2 && !["di", "da", "il", "la", "le", "e"].contains($0) }
    }

    // MARK: - Pokédex

    struct Species: Identifiable, Hashable {
        var id: Int
        var name: String
        var displayName: String {
            name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
        var spriteURL: URL? {
            URL(string: "https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/\(id).png")
        }
    }

    static let generations: [(name: String, range: ClosedRange<Int>)] = [
        ("I · Kanto", 1...151), ("II · Johto", 152...251), ("III · Hoenn", 252...386),
        ("IV · Sinnoh", 387...493), ("V · Unima", 494...649), ("VI · Kalos", 650...721),
        ("VII · Alola", 722...809), ("VIII · Galar", 810...905), ("IX · Paldea", 906...1025),
    ]

    func loadSpecies() async {
        guard species.isEmpty, !loadingSpecies else { return }
        loadingSpecies = true
        defer { loadingSpecies = false }
        struct Response: Decodable { var results: [Item]; struct Item: Decodable { var name: String } }
        guard let url = URL(string: "https://pokeapi.co/api/v2/pokemon-species?limit=1025"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let response = try? JSONDecoder().decode(Response.self, from: data) else {
            // Senza rete: numeri senza nome, così la griglia funziona comunque.
            species = (1...1025).map { Species(id: $0, name: "#\($0)") }
            return
        }
        species = response.results.enumerated().map { Species(id: $0.offset + 1, name: $0.element.name) }
    }
}
