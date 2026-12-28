import Foundation

/// Completa il catalogo giapponese e cinese tradizionale di TCGdex, che da solo è molto incompleto
/// (circa 3.900 foto su 13.000 carte giapponesi e decine di set vuoti, es. Eevee Heroes o Shiny Star V).
///
/// Per ogni carta senza foto prova, nell'ordine:
/// 1. la foto della stessa carta (sigla del set + numero) nel catalogo CardTrader;
/// 2. la foto sull'archivio TCGdex, che spesso esiste anche se l'elenco dice di no.
/// Le carte che TCGdex non ha vengono aggiunte da CardTrader.
public enum AsianCatalog {
    /// Riempie le foto mancanti (carte di set diversi, es. risultati di una ricerca).
    public static func fillImages(_ cards: [CardSummary], cardTrader: CardTraderCatalog?) async -> [CardSummary] {
        var result = cards
        var ctBySet: [String: [String: CardTraderCatalog.Hit]] = [:]
        var ctImages: [Int: String] = [:]
        var toCheck: [Int] = []
        for (i, card) in cards.enumerated() where card.imageBase == nil && card.externalImage == nil {
            let setCode = AsianSetIndex.setCode(cardID: card.id, localId: card.localId)
            if ctBySet[setCode] == nil { ctBySet[setCode] = await cardTraderCards(code: setCode, cardTrader: cardTrader) }
            let ctImage = ctBySet[setCode]?[CardTraderCatalog.numberKey(card.localId)]?.entry.image
            // Giapponese: la foto CardTrader è sicura. Cinese tradizionale: prima quella cinese di TCGdex.
            if card.origin != "zh-tw", let ctImage {
                result[i].externalImage = ctImage
            } else {
                ctImages[i] = ctImage
                toCheck.append(i)
            }
        }
        // Foto sull'archivio TCGdex: controllate in parallelo.
        let found = await withTaskGroup(of: (Int, String?).self) { group in
            for i in toCheck {
                let card = cards[i]
                group.addTask {
                    (i, await AsianSetIndex.shared.verifiedImageBase(cardID: card.id, localId: card.localId,
                                                                     language: card.origin == "zh-tw" ? "zh-tw" : "ja"))
                }
            }
            var bases: [Int: String] = [:]
            for await (i, base) in group { if let base { bases[i] = base } }
            return bases
        }
        for i in toCheck {
            if let base = found[i] { result[i].imageBase = base } else { result[i].externalImage = ctImages[i] }
        }
        return result
    }

    /// Tutte le carte di un set giapponese/cinese: quelle di TCGdex con le foto completate,
    /// più quelle che solo CardTrader conosce (stessa sigla, numero assente in TCGdex).
    public static func completeSet(_ cards: [CardSummary], setID: String, origin: String,
                            cardTrader: CardTraderCatalog?) async -> [CardSummary] {
        var result = await fillImages(cards, cardTrader: cardTrader)
        let known = Set(cards.map { CardTraderCatalog.numberKey($0.localId) })
        let extra = await cardTraderCards(code: setID, cardTrader: cardTrader)
            .filter { !known.contains($0.key) }
            .map { _, hit in summary(hit, origin: origin) }
        result += extra
        return result.sorted { numberOrder($0.localId, $1.localId) }
    }

    /// Carte giapponesi di CardTrader con questo nome inglese che TCGdex non ha (o non ha in quel set).
    public static func missingJapanese(englishName: String, number: String?, alreadyShown: [CardSummary],
                                cardTrader: CardTraderCatalog?) async -> [CardSummary] {
        guard let cardTrader, await cardTrader.hasData else { return [] }
        // Le sigle "CS…" di TCGdex giapponese sono in realtà set cinesi: escluse.
        let japaneseCodes = await AsianSetIndex.shared.japaneseCardTraderCodes().filter { !$0.hasPrefix("cs") && !$0.hasPrefix("cb") }
        guard !japaneseCodes.isEmpty else { return [] }
        let shown = Set(alreadyShown.map {
            AsianSetIndex.cardTraderCode(forSetID: AsianSetIndex.setCode(cardID: $0.id, localId: $0.localId))
                + "#" + CardTraderCatalog.numberKey($0.localId)
        })
        let hits = await cardTrader.search(name: englishName, number: number, onlyCodes: japaneseCodes)
        var seen = Set<String>()
        return hits.compactMap { hit in
            let key = (hit.expansionCode?.lowercased() ?? "") + "#" + CardTraderCatalog.numberKey(hit.entry.number)
            guard !shown.contains(key), seen.insert(key).inserted else { return nil }
            return summary(hit, origin: "ja")
        }
    }

    /// Foto di una carta giapponese/cinese singola (scheda della carta, carte già in collezione).
    public static func image(cardID: String, localId: String, origin: String, cardTrader: CardTraderCatalog?) async -> CardSummary? {
        // Solo i set dei cataloghi giapponese/cinese (le carte internazionali hanno altre foto di ripiego).
        guard await AsianSetIndex.shared.set(code: AsianSetIndex.setCode(cardID: cardID, localId: localId)) != nil else { return nil }
        let card = CardSummary(id: cardID, localId: localId, name: "", imageBase: nil, origin: origin)
        let filled = await fillImages([card], cardTrader: cardTrader)[0]
        return filled.imageBase == nil && filled.externalImage == nil ? nil : filled
    }

    // MARK: -

    private static func cardTraderCards(code: String, cardTrader: CardTraderCatalog?) async -> [String: CardTraderCatalog.Hit] {
        guard let cardTrader, let expansion = await cardTrader.expansion(code: AsianSetIndex.cardTraderCode(forSetID: code)) else { return [:] }
        var byNumber: [String: CardTraderCatalog.Hit] = [:]
        for hit in expansion.cards where !hit.entry.number.isEmpty {
            let key = CardTraderCatalog.numberKey(hit.entry.number)
            if byNumber[key] == nil { byNumber[key] = hit }
        }
        return byNumber
    }

    private static func summary(_ hit: CardTraderCatalog.Hit, origin: String) -> CardSummary {
        CardSummary(id: "ct-\(hit.entry.id)", localId: String(hit.entry.number.split(separator: "/").first ?? ""),
                    name: hit.entry.name, imageBase: nil, externalImage: hit.entry.image,
                    origin: origin, setLabel: hit.expansionName)
    }

    private static func numberOrder(_ a: String, _ b: String) -> Bool {
        let na = Int(a.filter(\.isNumber)) ?? Int.max, nb = Int(b.filter(\.isNumber)) ?? Int.max
        let la = a.filter(\.isLetter), lb = b.filter(\.isLetter)
        if la != lb { return la < lb }   // prima i numeri normali, poi le serie con lettere
        return na == nb ? a < b : na < nb
    }
}
