import CardPriceKit
import Foundation
import ImageIO

// Uso:
//   swift run pricecheck charizard                 → cerca per nome
//   swift run pricecheck --id swsh3-20 [--variant holo|normal|reverse|firstEdition]
//                        [--grade "PSA 10"] [--lang it] [--currency EUR]
//
// Fonti opzionali tramite variabili d'ambiente:
//   CARDTRADER_TOKEN=...  EBAY_CLIENT_ID=...  EBAY_CLIENT_SECRET=...  EBAY_MARKETPLACE=EBAY_IT

let args = Array(CommandLine.arguments.dropFirst())
func value(after flag: String) -> String? {
    args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
}
let env = ProcessInfo.processInfo.environment

var service = PriceService()
if let token = env["CARDTRADER_TOKEN"], !token.isEmpty {
    service.cardTrader = CardTraderClient(token: token)
}
if let id = env["EBAY_CLIENT_ID"], let secret = env["EBAY_CLIENT_SECRET"] {
    service.ebay = EbayClient(clientID: id, clientSecret: secret, marketplace: env["EBAY_MARKETPLACE"] ?? "EBAY_IT")
}
let settings = PriceSettings(currency: value(after: "--currency") ?? "EUR", language: .it)

do {
    if let id = value(after: "--id") {
        let variant = CardVariant(rawValue: value(after: "--variant") ?? "") ?? .normal
        let grading = value(after: "--grade").flatMap { g -> Grading? in
            let parts = g.split(separator: " ")
            return parts.count == 2 ? Grading(company: String(parts[0]), grade: String(parts[1])) : nil
        }
        let request = PriceRequest(cardID: id, variant: variant, grading: grading, cardLanguage: value(after: "--lang"), condition: CardCondition(rawValue: value(after: "--condition") ?? "") ?? .nearMint)
        let (card, estimate) = try await service.estimate(request, settings: settings)
        print("\(card.name) — \(card.set.name) #\(card.localId) [\(variant.displayName)\(grading.map { ", " + $0.displayName } ?? "")]")
        print("Varianti disponibili: \(card.availableVariants.map(\.displayName).joined(separator: ", "))")
        for q in estimate.quotes {
            let n = q.sampleSize.map { " n=\($0)" } ?? ""
            print(String(format: "  %-13@ %-22@ %8.2f %@  (originale %.2f %@)%@",
                         q.source.displayName, q.metric, q.amount, q.currency, q.originalAmount, q.originalCurrency, n))
        }
        for q in estimate.discarded { print("  scartato (fuori media): \(q.source.displayName) \(q.amount)") }
        for (source, message) in estimate.failures { print("  ⚠️ \(source): \(message)") }
        print(String(format: "  → Valore medio: %.2f %@", estimate.value, estimate.currency))
        if service.ebay != nil { print("  eBay query: \(PriceService.ebayQuery(for: card, variant: variant, grading: grading))") }
    } else if let spec = value(after: "--compare"), let ct = service.cardTrader {
        // --compare "id|variante|lingua|blueprint" → confronto CardTrader vs Cardmarket con il metodo dell'app.
        let parts = spec.split(separator: "|").map(String.init)
        let (id, variant, lang, bp) = (parts[0], CardVariant(rawValue: parts[1]) ?? .holo, parts[2], Int(parts[3]) ?? 0)
        let card = try await TCGdexClient().card(id: id, language: .it)
        let cm = PriceService.rawQuotes(from: card, variant: variant, cardmarketMetric: .trend, language: lang).first
        let products = try await ct.products(blueprintID: bp)
        let ctQuote = CardTraderClient.quote(from: products, variant: variant, language: lang, blueprintID: bp)
        let ctAny = CardTraderClient.quote(from: products, variant: variant, language: nil, blueprintID: bp)
        let raw = card.pricing?.cardmarket
        // Statistiche alternative sugli annunci italiani NM.
        let itPrices = products.filter { p in
            (p.graded != true) && (p.quantity ?? 1) > 0
            && (p.properties_hash?["pokemon_language"]?.stringValue.map { CardLanguage.matches(propertyValue: $0, language: lang) } ?? false)
            && ((p.properties_hash?["condition"]?.stringValue ?? "Near Mint").lowercased().contains("mint"))
            && ((p.properties_hash?["pokemon_reverse"]?.boolValue ?? false) == (variant == .reverse))
        }.compactMap { p in (p.price?.cents ?? p.price_cents).map { Double($0) / 100 } }.sorted()
        func med(_ a: ArraySlice<Double>) -> Double? { guard !a.isEmpty else { return nil }; let s = Array(a); return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2 }
        let q25 = itPrices.isEmpty ? nil : itPrices[Int(Double(itPrices.count - 1) * 0.25)]
        print("   alt: med10=\(med(itPrices.prefix(10)).map { String(format: "%.2f", $0) } ?? "-") p25=\(q25.map { String(format: "%.2f", $0) } ?? "-") medTutti=\(med(itPrices[...]).map { String(format: "%.2f", $0) } ?? "-")")
        func f(_ d: Double?) -> String { d.map { String(format: "%.2f", $0) } ?? "-" }
        print([card.name, id, variant.rawValue,
               "CT_it=\(f(ctQuote?.amount)) (n=\(ctQuote?.sampleSize ?? 0), min \(f(ctQuote?.extras["Minimo"])))",
               "CT_tutte=\(f(ctAny?.amount))",
               "CM_\(cm?.metric ?? "-")=\(f(cm?.amount))",
               "CM low=\(f(raw?.low)) avg=\(f(raw?.avg)) avg30=\(f(raw?.avg30)) trendRev=\(f(raw?.trendHolo))"].joined(separator: " | "))
    } else if let path = value(after: "--scan") {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { print("immagine non valida"); exit(1) }
        let start = Date()
        let scan = await CardTextReader.read(image, debug: env["DEBUG_SCAN"] != nil)
        print("Letto: nome=\(scan.name ?? "-") numero=\(scan.number ?? "-")/\(scan.total ?? "-") lingua=\(scan.language ?? "-") sigla=\(scan.setCode ?? "-") (\(String(format: "%.1f", Date().timeIntervalSince(start)))s)")
        let matches = await CardMatcher(catalogLanguage: .it).matches(for: scan)
        for m in matches.prefix(5) { print(String(format: "  %.2f  %@  %@  %@", m.confidence, m.card.id, m.card.name, m.setName ?? "")) }
        if let ct = service.cardTrader, let number = scan.number, (matches.first?.confidence ?? 0) < 0.8 {
            let catalog = CardTraderCatalog(client: ct, fileURL: URL(fileURLWithPath: env["CT_INDEX"] ?? "ct-index.json"))
            _ = number
            for (hit, score) in await catalog.scanMatches(for: scan).prefix(5) {
                print(String(format: "  CT %.2f  ct-%d  %@  %@", score, hit.entry.id, hit.entry.name, hit.expansionName))
            }
        }
    } else if let q = value(after: "--ctindex"), let ct = service.cardTrader {
        let file = URL(fileURLWithPath: env["CT_INDEX"] ?? "ct-index.json")
        let catalog = CardTraderCatalog(client: ct, fileURL: file)
        let start = Date()
        await catalog.startBuilding().value
        print("Indice: \(await catalog.currentProgress()) in \(Int(Date().timeIntervalSince(start)))s")
        let (name, number) = TCGdexClient.parseQuery(q)
        for h in await catalog.search(name: name, number: number) { print("ct-\(h.entry.id)\t\(h.entry.name) #\(h.entry.number)\t\(h.expansionName)") }
    } else if let q = value(after: "--ja"), let ct = service.cardTrader {
        // --ja "dex|Nome inglese" o --ja "set:SV2a" → carte giapponesi con foto, come nell'app (indice CT già scaricato).
        let catalog = CardTraderCatalog(client: ct, fileURL: URL(fileURLWithPath: env["CT_INDEX"] ?? "ct-index.json"))
        var cards: [CardSummary]
        if q.hasPrefix("set:") {
            let (details, origin) = try await TCGdexClient().asianSet(id: String(q.dropFirst(4)))
            let base = details.cards.map { CardSummary(id: $0.id, localId: $0.localId, name: $0.name, imageBase: $0.image, origin: origin) }
            print("TCGdex: \(base.count) carte, \(base.filter { $0.imageBase != nil }.count) con foto")
            cards = await AsianCatalog.completeSet(base, setID: details.id, origin: origin, cardTrader: catalog)
        } else {
            let parts = q.split(separator: "|").map(String.init)
            let base = try await TCGdexClient().japaneseCards(dexID: Int(parts[0])!)
            print("TCGdex: \(base.count) carte, \(base.filter { $0.imageBase != nil }.count) con foto")
            cards = await AsianCatalog.fillImages(base, cardTrader: catalog)
            cards += await AsianCatalog.missingJapanese(englishName: parts[1], number: nil, alreadyShown: cards, cardTrader: catalog)
        }
        let withPhoto = cards.filter { $0.thumbnailURL != nil }.count
        print("Totale: \(cards.count) carte, \(withPhoto) con foto")
        for c in cards.prefix(400) { print("\(c.id)\t#\(c.localId)\t\(c.name)\t\(c.setLabel ?? "")\t\(c.thumbnailURL?.absoluteString ?? "NESSUNA FOTO")") }
    } else if let q = value(after: "--ct"), let ct = service.cardTrader {
        let (name, number) = TCGdexClient.parseQuery(q)
        let start = Date()
        let hits = try await ct.searchCards(name: name, number: number)
        for h in hits { print("ct-\(h.blueprint.id)\t\(h.blueprint.name)\t\(h.expansionName)") }
        print("(\(hits.count) risultati in \(Int(Date().timeIntervalSince(start)))s)")
    } else if let name = args.first {
        let results = try await TCGdexClient().search(name: name, language: .it, limit: 15)
        for r in results { print("\(r.id)\t\(r.name)") }
    } else {
        print("Uso: pricecheck <nome> | --id <id> [--variant holo] [--grade \"PSA 10\"]")
    }
} catch {
    print("Errore: \(error.localizedDescription)")
    exit(1)
}
