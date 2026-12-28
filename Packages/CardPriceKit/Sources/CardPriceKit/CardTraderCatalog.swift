import Foundation

/// Indice completo delle carte di CardTrader (tutte le ~860 espansioni Pokémon, promo e giapponesi comprese),
/// salvato sul telefono. Si scarica una volta (pochi minuti, ~12 MB) e poi si aggiorna solo con le novità:
/// la ricerca diventa istantanea e trova anche le carte che il catalogo TCGdex non ha.
public actor CardTraderCatalog {
    public struct Entry: Codable, Sendable, Hashable {
        public var id: Int
        public var name: String
        public var number: String
        public var rarity: String?
        public var image: String?
    }

    struct ExpansionIndex: Codable, Sendable {
        var name: String
        var code: String?
        var fetched: Date
        var cards: [Entry]
        /// Prodotti sigillati (buste, ETB, box...). nil = indice vecchio, da riscaricare.
        var sealed: [Entry]?
    }

    public struct Progress: Sendable, Equatable {
        public var done: Int
        public var total: Int
        public var isComplete: Bool { total > 0 && done >= total }
        public var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
    }

    public struct Hit: Sendable, Hashable, Identifiable {
        public var entry: Entry
        public var expansionName: String
        public var expansionCode: String?
        public var id: Int { entry.id }
    }

    private let client: CardTraderClient
    private let fileURL: URL
    private var index: [Int: ExpansionIndex]?
    private var buildTask: Task<Void, Never>?
    public private(set) var progress = Progress(done: 0, total: 0)
    /// Se il catalogo ha più di questi giorni si riscaricano i set promo e i più recenti (ricevono carte nuove).
    static let refreshDays: Double = 3

    public init(client: CardTraderClient, fileURL: URL) {
        self.client = client
        self.fileURL = fileURL
    }

    // MARK: - Costruzione

    /// Avvia (o riprende) il download in sottofondo; le chiamate successive aspettano lo stesso lavoro.
    @discardableResult
    public func startBuilding() -> Task<Void, Never> {
        if let buildTask { return buildTask }
        let task = Task { await self.build() }
        buildTask = task
        return task
    }

    private func build() async {
        loadIfNeeded()
        defer { buildTask = nil }
        guard let expansions = try? await client.pokemonExpansions() else { return }
        let now = Date()
        let recentIDs = Set(expansions.sorted { $0.id > $1.id }.prefix(30).map(\.id))
        let todo = expansions.filter { e in
            guard let existing = index?[e.id] else { return true }
            if existing.sealed == nil { return true }   // indice senza sigillati: va aggiornato
            let stale = now.timeIntervalSince(existing.fetched) > Self.refreshDays * 86_400
            return stale && (recentIDs.contains(e.id) || e.name.lowercased().contains("promo"))
        }
        // Prima promo e set recenti: sono quelli che più spesso mancano dal catalogo TCGdex.
        let ordered = todo.sorted { a, b in
            let pa = a.name.lowercased().contains("promo") || recentIDs.contains(a.id)
            let pb = b.name.lowercased().contains("promo") || recentIDs.contains(b.id)
            return pa != pb ? pa : a.id > b.id
        }
        progress = Progress(done: expansions.count - ordered.count, total: expansions.count)
        var sinceSave = 0
        // 3 download alla volta: il client rispetta comunque la pausa minima tra le richieste.
        await withTaskGroup(of: (CardTraderClient.Expansion, [CardTraderClient.Blueprint]?).self) { group in
            var iterator = ordered.makeIterator()
            for _ in 0..<3 {
                guard let e = iterator.next() else { break }
                group.addTask { [client] in (e, try? await client.downloadBlueprints(expansionID: e.id)) }
            }
            while let (expansion, blueprints) = await group.next() {
                if let blueprints {
                    index?[expansion.id] = ExpansionIndex(
                        name: expansion.name, code: expansion.code, fetched: Date(),
                        cards: blueprints.filter(\.isSingleCard).map { bp in
                            Entry(id: bp.id, name: bp.name,
                                  number: bp.fixed_properties?["collector_number"]?.stringValue ?? "",
                                  rarity: bp.fixed_properties?["pokemon_rarity"]?.stringValue,
                                  image: bp.image_url)
                        },
                        sealed: blueprints.filter { !$0.isSingleCard }.map { bp in
                            Entry(id: bp.id, name: bp.name, number: "", rarity: nil, image: bp.image_url)
                        })
                }
                progress.done += 1
                sinceSave += 1
                if sinceSave >= 40 { save(); sinceSave = 0 }
                if Task.isCancelled { continue }
                if let e = iterator.next() {
                    group.addTask { [client] in (e, try? await client.downloadBlueprints(expansionID: e.id)) }
                }
            }
        }
        save()
        // Espansioni fallite (rete): restano da scaricare al prossimo avvio.
        progress.done = index?.count ?? 0
        progress.total = max(progress.total, progress.done)
    }

    // MARK: - Ricerca

    /// Cerca per nome (anche parziale) e, se indicato, numero di collezione.
    /// `onlyCodes`: solo le espansioni con queste sigle (minuscole), es. i set giapponesi.
    public func search(name: String, number: String?, onlyCodes: Set<String>? = nil, limit: Int = 200) -> [Hit] {
        loadIfNeeded()
        let target = CardTraderClient.normalize(name)
        guard !target.isEmpty, let index else { return [] }
        let wantedNumber = number.map(CardTraderClient.trimNumber)
        var hits: [Hit] = []
        for (_, expansion) in index.sorted(by: { $0.key > $1.key }) {
            if let onlyCodes, !onlyCodes.contains(expansion.code?.lowercased() ?? "") { continue }
            for card in expansion.cards where CardTraderClient.normalize(card.name).contains(target) {
                if let wantedNumber {
                    let digits = String(card.number.split(separator: "/").first ?? "")
                    let plain = digits.filter(\.isNumber)
                    guard CardTraderClient.trimNumber(plain) == wantedNumber
                        || CardTraderClient.trimNumber(digits) == wantedNumber else { continue }
                }
                hits.append(Hit(entry: card, expansionName: expansion.name, expansionCode: expansion.code))
                if hits.count >= limit { return hits }
            }
        }
        return hits
    }

    /// Per lo scanner: carte con quel numero, ordinate per somiglianza del nome letto e sigla del set.
    /// Serve per le promo e le carte che il catalogo TCGdex non ha (es. Kyogre ex "MEP 117").
    /// `onlyChinese`: solo i set in cinese semplificato (sigle CSV…, CBB…, promo cinesi).
    public func scanMatches(number: String, total: String?, names: [String], setCode: String?,
                            alternativeCodes: [String] = [], onlyChinese: Bool = false) -> [(hit: Hit, score: Double)] {
        loadIfNeeded()
        guard let index else { return [] }
        let wanted = CardTraderClient.trimNumber(number)
        let code = setCode.map(Self.normalizedCode)
        let otherCodes = Set(alternativeCodes.map(Self.normalizedCode))
        var results: [(Hit, Double)] = []
        for (_, expansion) in index {
            if onlyChinese && !Self.isSimplifiedChinese(expansion) { continue }
            let expansionCode = expansion.code.map(Self.normalizedCode)
            let codeMatches = code != nil && expansionCode == code
            // Sigla letta con una lettera sbagliata ("CS5" invece di "CSV5"): vale meno.
            let codeAlmost = !codeMatches && onlyChinese && expansionCode.map { e in
                ([code].compactMap { $0 } + otherCodes).contains { Self.almostSameCode($0, e) }
            } == true
            for card in expansion.cards {
                // "TM 94", "094/102", "117" → confronto solo sulle cifre del numero.
                let parts = card.number.split(separator: "/")
                let digits = String(parts.first ?? "").filter(\.isNumber)
                guard !digits.isEmpty, CardTraderClient.trimNumber(digits) == wanted else { continue }
                let nameScore = names.map { CardMatcher.similarity($0, card.name) }.max() ?? 0
                var score = 0.6 * nameScore + (codeMatches ? 0.4 : codeAlmost ? 0.3 : 0)
                if let total, parts.count == 2, CardTraderClient.trimNumber(String(parts[1]).filter(\.isNumber)) == CardTraderClient.trimNumber(total) {
                    score += 0.15
                }
                guard score >= 0.4 else { continue }
                results.append((Hit(entry: card, expansionName: expansion.name, expansionCode: expansion.code), min(1, score)))
            }
        }
        return results.sorted { $0.1 > $1.1 }.prefix(12).map { ($0.0, $0.1) }
    }

    /// Cerca le carte lette dallo scanner nel catalogo CardTrader (promo, cinesi semplificate...).
    /// Per le carte cinesi il nome viene tradotto in inglese (i nomi CardTrader sono in inglese).
    public func scanMatches(for scan: ScannedCard) async -> [(hit: Hit, score: Double)] {
        guard let number = scan.number else { return [] }
        var names = [scan.name].compactMap { $0 } + scan.alternativeNames
        let chinese = scan.language?.hasPrefix("zh") == true
        if chinese {
            for name in names { if let english = await ChineseNames.shared.english(for: name) { names.append(english) } }
        }
        return scanMatches(number: number, total: scan.total, names: names, setCode: scan.setCode,
                           alternativeCodes: scan.alternativeSetCodes, onlyChinese: chinese && scan.language != "zh-tw")
    }

    /// "CSV7C" e "csv7", "CBB1C" e "cbb1c" sono la stessa sigla.
    static func normalizedCode(_ code: String) -> String {
        var c = code.lowercased()
        if c.count > 3, c.hasSuffix("c"), c.hasPrefix("c") { c.removeLast() }
        return c
    }

    /// Stesse cifre e al massimo una lettera di differenza (es. "cs5" e "csv5", ma non "csv5" e "csv6").
    static func almostSameCode(_ a: String, _ b: String) -> Bool {
        guard a.filter(\.isNumber) == b.filter(\.isNumber), !a.filter(\.isNumber).isEmpty else { return false }
        let la = Array(a.filter(\.isLetter)), lb = Array(b.filter(\.isLetter))
        if la == lb { return true }
        if abs(la.count - lb.count) > 1 { return false }
        let (short, long) = la.count <= lb.count ? (la, lb) : (lb, la)
        if short.count == long.count { return zip(short, long).filter { $0 != $1 }.count <= 1 }
        for i in 0..<long.count where Array(long[..<i] + long[(i + 1)...]) == short { return true }
        return false
    }

    static func isSimplifiedChinese(_ expansion: ExpansionIndex) -> Bool {
        let name = expansion.name.lowercased()
        let code = expansion.code?.lowercased() ?? ""
        return name.contains("simplified chinese") || name.hasPrefix("gem pack")
            || ((code.hasPrefix("cs") || code.hasPrefix("cb")) && expansion.name.hasPrefix("C"))
    }

    /// Numero della carta senza zeri iniziali né totale: "006/165" → "6", "TG05/TG30" → "tg5".
    public static func numberKey(_ number: String) -> String {
        let first = String(number.split(separator: "/").first ?? "").trimmingCharacters(in: .whitespaces)
        let letters = first.filter(\.isLetter).lowercased()
        let digits = CardTraderClient.trimNumber(first.filter(\.isNumber))
        return letters + digits
    }

    /// Tutte le carte di un'espansione CardTrader dalla sua sigla (es. "csv7"), ordinate per numero.
    public func expansion(code: String) -> (name: String, cards: [Hit])? {
        loadIfNeeded()
        let wanted = code.lowercased()
        guard let (_, expansion) = index?.first(where: { $0.value.code?.lowercased() == wanted }) else { return nil }
        let cards = expansion.cards
            .sorted { a, b in
                let na = Int(a.number.split(separator: "/").first?.filter(\.isNumber) ?? "") ?? Int.max
                let nb = Int(b.number.split(separator: "/").first?.filter(\.isNumber) ?? "") ?? Int.max
                return na == nb ? a.number < b.number : na < nb
            }
            .map { Hit(entry: $0, expansionName: expansion.name, expansionCode: expansion.code) }
        return (expansion.name, cards)
    }

    /// Prodotti sigillati: ogni parola cercata deve comparire nel nome del prodotto o dell'espansione.
    public func searchSealed(words: [String], limit: Int = 80) -> [Hit] {
        loadIfNeeded()
        let wanted = words.map(CardTraderClient.normalize).filter { !$0.isEmpty }
        guard !wanted.isEmpty, let index else { return [] }
        var hits: [Hit] = []
        for (_, expansion) in index.sorted(by: { $0.key > $1.key }) {
            let expansionText = CardTraderClient.normalize(expansion.name)
            for product in expansion.sealed ?? [] {
                let text = CardTraderClient.normalize(product.name) + expansionText
                guard wanted.allSatisfy({ text.contains($0) }) else { continue }
                hits.append(Hit(entry: product, expansionName: expansion.name, expansionCode: expansion.code))
                if hits.count >= limit { return hits }
            }
        }
        return hits
    }

    public struct ExpansionSummary: Sendable, Hashable {
        public var id: Int
        public var code: String
        public var name: String
        public var cardCount: Int
        public var isSimplifiedChinese: Bool
    }

    /// Tutte le espansioni dell'indice con sigla e numero di carte (per gli elenchi dei set per lingua).
    public func expansionSummaries() -> [ExpansionSummary] {
        loadIfNeeded()
        return (index ?? [:]).compactMap { id, expansion in
            guard let code = expansion.code, !code.isEmpty else { return nil }
            return ExpansionSummary(id: id, code: code.lowercased(), name: expansion.name,
                                    cardCount: expansion.cards.count, isSimplifiedChinese: Self.isSimplifiedChinese(expansion))
        }
    }

    /// Carta dell'indice per id (per aggiungerla alla collezione).
    public func entry(id: Int) -> Hit? {
        loadIfNeeded()
        for (_, expansion) in index ?? [:] {
            if let card = expansion.cards.first(where: { $0.id == id }) {
                return Hit(entry: card, expansionName: expansion.name, expansionCode: expansion.code)
            }
        }
        return nil
    }

    public func currentProgress() -> Progress {
        loadIfNeeded()
        if progress.total == 0, let index, !index.isEmpty { return Progress(done: index.count, total: 0) }
        return progress
    }

    /// true se almeno una volta il catalogo è stato scaricato tutto.
    public var hasData: Bool {
        loadIfNeeded()
        return !(index?.isEmpty ?? true)
    }

    // MARK: - Salvataggio

    private func loadIfNeeded() {
        guard index == nil else { return }
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([Int: ExpansionIndex].self, from: data) {
            index = saved
        } else {
            index = [:]
        }
    }

    private func save() {
        guard let index, let data = try? JSONEncoder().encode(index) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
