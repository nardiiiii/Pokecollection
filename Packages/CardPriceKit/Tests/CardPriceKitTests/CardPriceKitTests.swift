import Foundation
import Testing
@testable import CardPriceKit

private func quote(_ source: PriceSourceID, _ amount: Double) -> PriceQuote {
    PriceQuote(source: source, metric: "x", originalAmount: amount, originalCurrency: "EUR",
               amount: amount, currency: "EUR", updated: nil)
}

private let equalWeights = PriceAggregator(weights: [.cardmarket: 1, .ebaySold: 1])

@Test func averagesTwoSources() {
    let estimate = equalWeights.aggregate([quote(.cardmarket, 40), quote(.ebaySold, 30)], currency: "EUR")
    #expect(estimate?.value == 35)
}

@Test func respectsWeights() {
    let aggregator = PriceAggregator(weights: [.cardmarket: 3, .ebaySold: 1])
    let estimate = aggregator.aggregate([quote(.cardmarket, 40), quote(.ebaySold, 20)], currency: "EUR")
    #expect(estimate?.value == 35)
}

@Test func zeroWeightIgnoresSource() {
    let aggregator = PriceAggregator(weights: [.ebaySold: 0])
    let estimate = aggregator.aggregate([quote(.cardmarket, 40), quote(.ebaySold, 20)], currency: "EUR")
    #expect(estimate?.value == 40)
}

@Test func discardsOutliersWithThreeOrMoreQuotes() {
    let estimate = equalWeights.aggregate(
        [quote(.cardmarket, 10), quote(.ebaySold, 11), quote(.cardmarket, 100)], currency: "EUR")
    #expect(estimate?.value == 10.5)
    #expect(estimate?.discarded.count == 1)
}

@Test func defaultWeightsCountEbayListingsHalf() {
    // (40 × 1 + 25 × 0,5) / 1,5 = 35
    let estimate = PriceAggregator().aggregate([quote(.cardmarket, 40), quote(.ebayListings, 25)], currency: "EUR")
    #expect(estimate?.value == 35)
}

@Test func noQuotesMeansNoEstimate() {
    #expect(PriceAggregator().aggregate([], currency: "EUR") == nil)
}

@Test func parsesTCGdexPricingAndPicksVariant() throws {
    let json = """
    {"id":"sv01-001","localId":"001","name":"Pineco","set":{"id":"sv01","name":"Scarlatto e Violetto"},
     "variants":{"normal":true,"reverse":true,"holo":false,"firstEdition":false},
     "pricing":{
       "cardmarket":{"updated":"2026-11-18T22:24:06.758Z","unit":"EUR","avg":0.04,"low":0.02,"trend":0.03,
                     "avg7":0.03,"avg30":0.03,"trend-holo":0.16,"avg30-holo":0.16,"avg-holo":null},
       "tcgplayer":{"unit":"USD","updated":"2026-11-18T22:24:07.090Z",
                    "normal":{"lowPrice":0.01,"marketPrice":0.05},
                    "reverse-holofoil":{"lowPrice":0.1,"midPrice":0.3,"marketPrice":0.25}}}}
    """
    let card = try JSONDecoder.tcgdex.decode(TCGdexCard.self, from: Data(json.utf8))
    #expect(card.availableVariants == [.normal, .reverse])

    let normal = PriceService.rawQuotes(from: card, variant: .normal, cardmarketMetric: .trend)
    #expect(normal.map(\.originalAmount) == [0.03])      // solo Cardmarket: TCGplayer non è più una fonte

    let reverse = PriceService.rawQuotes(from: card, variant: .reverse, cardmarketMetric: .trend)
    #expect(reverse.map(\.originalAmount) == [0.16])     // campi "-holo" = reverse
}

@Test func firstEditionDoesNotUseCardmarketUnlimitedPrice() throws {
    let json = """
    {"id":"base1-4","localId":"4","name":"Charizard","set":{"id":"base1","name":"Base"},
     "pricing":{"cardmarket":{"unit":"EUR","trend":441.68}}}
    """
    let card = try JSONDecoder.tcgdex.decode(TCGdexCard.self, from: Data(json.utf8))
    #expect(PriceService.rawQuotes(from: card, variant: .firstEdition, cardmarketMetric: .trend).isEmpty)
    #expect(PriceService.rawQuotes(from: card, variant: .holo, cardmarketMetric: .trend).count == 1)
}

// MARK: - eBay / CardTrader / ricerca

private func listing(_ title: String, _ price: Double, _ currency: String = "EUR") -> EbayClient.Listing {
    .init(title: title, price: price, currency: currency, date: nil)
}

private let sampleListings = [
    listing("Charizard VMAX 020/189 Darkness Ablaze Pokemon", 40), listing("Pokemon Charizard VMAX 20/189 NM", 42),
    listing("Charizard VMAX 020/189 PSA 10 Gem Mint", 300), listing("Lotto 10 carte pokemon charizard vmax 020/189", 15),
    listing("Charizard VMAX 074/073 Champion's Path", 90), listing("Charizard VMAX 020/189 ITA", 38),
    listing("Charizard VMAX 020/189", 45, "USD"), listing("CGC 9.5 Charizard VMAX 020/189", 120),
    listing("PSA 9 Charizard VMAX 020/189", 110),
]

@Test func ebayRawFiltersGradedLotsAndWrongNumbers() throws {
    let quote = try #require(EbayClient.quote(from: sampleListings, source: .ebaySold, query: "q", number: "20",
                                              grading: nil, marketplace: "EBAY_IT"))
    #expect(quote.amount == 40)          // mediana di 38, 40, 42
    #expect(quote.sampleSize == 3)
}

@Test func ebayGradedMatchesExactGrade() throws {
    let psa9 = try #require(EbayClient.quote(from: sampleListings, source: .ebaySold, query: "q", number: "20",
                                             grading: Grading(company: "PSA", grade: "9"), marketplace: "EBAY_IT"))
    #expect(psa9.amount == 110)
    let cgc = try #require(EbayClient.quote(from: sampleListings, source: .ebaySold, query: "q", number: "20",
                                            grading: Grading(company: "CGC", grade: "9.5"), marketplace: "EBAY_IT"))
    #expect(cgc.amount == 120)
}

@Test func cardTraderFiltersConditionLanguageAndReverse() throws {
    let json = """
    {"123":[
     {"quantity":1,"price_cents":3500,"price_currency":"EUR","properties_hash":{"condition":"Near Mint","pokemon_language":"it"}},
     {"quantity":2,"price":{"cents":3000,"currency":"EUR"},"properties_hash":{"condition":"Near Mint","pokemon_language":"it"}},
     {"quantity":1,"price_cents":900,"price_currency":"EUR","properties_hash":{"condition":"Played","pokemon_language":"it"}},
     {"quantity":1,"price_cents":4000,"price_currency":"EUR","properties_hash":{"condition":"Near Mint","pokemon_language":"en"}},
     {"quantity":1,"price_cents":800,"price_currency":"EUR","properties_hash":{"condition":"Near Mint","pokemon_reverse":true}}
    ]}
    """
    let products = try JSONDecoder().decode([String: [CardTraderClient.Product]].self, from: Data(json.utf8)).values.flatMap { $0 }
    #expect(CardTraderClient.quote(from: products, variant: .holo, language: "it", blueprintID: 1)?.amount == 32.5)
    #expect(CardTraderClient.quote(from: products, variant: .holo, language: "en", blueprintID: 1)?.amount == 40)
    #expect(CardTraderClient.quote(from: products, variant: .reverse, language: nil, blueprintID: 1)?.amount == 8)
}

@Test func parsesSearchQueries() {
    #expect(TCGdexClient.parseQuery("Pikachu 025/165") == ("Pikachu", "025"))
    #expect(TCGdexClient.parseQuery("Charizard VMAX 20") == ("Charizard VMAX", "20"))
    #expect(TCGdexClient.parseQuery("Mew") == ("Mew", nil))
    #expect(TCGdexClient.parseQuery("Porygon2") == ("Porygon2", nil))
}

@Test func excludesPocketDigitalCards() {
    #expect(TCGdexClient.isDigitalOnly(id: "A1a-025"))
    #expect(TCGdexClient.isDigitalOnly(id: "P-A-001"))
    #expect(!TCGdexClient.isDigitalOnly(id: "sv03.5-025"))
    #expect(!TCGdexClient.isDigitalOnly(id: "base1-4"))
}

@Test func mergeKeepsEnglishCatalogAndLocalizedNames() {
    let english = [CardSummary(id: "gym1-1", localId: "1", name: "Blaine's Moltres", imageBase: "en/1"),
                   CardSummary(id: "sv01-1", localId: "1", name: "Pineco", imageBase: "en/2")]
    let italian = [CardSummary(id: "sv01-1", localId: "1", name: "Pineco IT", imageBase: nil),
                   CardSummary(id: "it-only", localId: "9", name: "Solo IT", imageBase: "it/9")]
    let merged = TCGdexClient.merge(base: english, localized: italian)
    #expect(merged.map(\.id) == ["gym1-1", "sv01-1", "it-only"])
    #expect(merged[1].name == "Pineco IT")
    #expect(merged[1].imageBase == "en/2")   // immagine italiana mancante → inglese
}

@Test func classicCollectionPrintedNumbers() {
    #expect(ClassicCollections.printedNumber(forCardID: "30th-c-018") == "94/102")
    #expect(ClassicCollections.printedNumber(forCardID: "30th-c-001") == "4/102")
    #expect(ClassicCollections.printedNumber(forCardID: "30th-090") == nil)
    #expect(ClassicCollections.parentSetID(forCardID: "30th-c-018") == "30th")
    #expect(CardSummary(id: "30th-c-018", localId: "018", name: "Gengar", imageBase: nil).displayNumber == "94/102")
}

// MARK: - Lingua

@Test func ebayTitleLanguageFilter() {
    #expect(CardLanguage.title("Gengar 94/102 30th ITA holo", matches: "it"))
    #expect(CardLanguage.title("Carta Pokemon Gengar 94/102 italiano", matches: "it"))
    #expect(!CardLanguage.title("Gengar 94/102 30th ENG", matches: "it"))
    #expect(!CardLanguage.title("Gengar 94/102 30th", matches: "it"))        // lingua non indicata
    #expect(CardLanguage.title("Gengar 94/102 30th", matches: "en"))         // inglese = default
    #expect(!CardLanguage.title("Gengar 94/102 JAP japanese", matches: "en"))
    #expect(!CardLanguage.title("Gengar 94/102 ITA", matches: "en"))
}

@Test func ebayQuoteUsesOnlyCardLanguage() throws {
    let listings = [
        EbayClient.Listing(title: "Gengar 94/102 30th ITA", price: 30, currency: "EUR", date: nil),
        EbayClient.Listing(title: "Gengar 94/102 30th italiano", price: 34, currency: "EUR", date: nil),
        EbayClient.Listing(title: "Gengar 94/102 30th ENG", price: 50, currency: "EUR", date: nil),
        EbayClient.Listing(title: "Gengar 94/102 30th", price: 48, currency: "EUR", date: nil),
    ]
    let it = try #require(EbayClient.quote(from: listings, source: .ebaySold, query: "q", number: "94",
                                           grading: nil, marketplace: "EBAY_IT", language: "it"))
    #expect(it.amount == 32)
    let en = try #require(EbayClient.quote(from: listings, source: .ebaySold, query: "q", number: "94",
                                           grading: nil, marketplace: "EBAY_IT", language: "en"))
    #expect(en.amount == 49)
}

@Test func sourceLanguageSupport() {
    #expect(PriceSourceID.ebaySold.languageSupport(for: "it") == .exact)
    #expect(PriceSourceID.cardmarket.languageSupport(for: "en") == .exact)
    #expect(PriceSourceID.cardmarket.languageSupport(for: "it") == .mixed)
    #expect(PriceSourceID.cardtrader.languageSupport(for: "it") == .exact)
    #expect(CardLanguage.matches(propertyValue: "Italian", language: "it"))
    #expect(!CardLanguage.matches(propertyValue: "en", language: "it"))
}

@Test func cardmarketLinkFiltersByLanguage() {
    #expect(PriceService.cardmarketURL(productID: 918982, name: "x", language: "it")?.absoluteString
            == "https://www.cardmarket.com/it/Pokemon/Products?idProduct=918982&language=5")
    #expect(PriceService.cardmarketURL(productID: 918982, name: "x", language: nil)?.absoluteString
            == "https://www.cardmarket.com/it/Pokemon/Products?idProduct=918982")
    #expect(PriceService.cardmarketURL(productID: nil, name: "Gengar", language: "it")?.absoluteString.contains("Search") == true)
}

@Test func sealedQuoteFiltersEmptyAndWrongLanguage() throws {
    func l(_ t: String, _ p: Double) -> EbayClient.Listing { .init(title: t, price: p, currency: "EUR", date: nil) }
    let listings = [
        l("Pokemon Fiamme Spettrali Elite Trainer Box ITA sigillato", 55),
        l("Elite Trainer Box Fiamme Spettrali italiano nuovo", 59),
        l("Elite Trainer Box Fiamme Spettrali ITA VUOTO", 12),
        l("Elite Trainer Box Fiamme Spettrali ENG", 70),
        l("Box Fiamme Spettrali ITA aperto", 20),
    ]
    let quote = try #require(EbayClient.sealedQuote(from: listings, source: .ebaySold, query: "q",
                                                    mustContain: ["Spettrali", "elite", "trainer"], language: "it",
                                                    marketplace: "EBAY_IT"))
    #expect(quote.amount == 57)
    #expect(quote.sampleSize == 2)
}

@Test func cardTraderSealedQuoteUsesOnlyLanguage() throws {
    let json = """
    {"1":[
     {"quantity":1,"price_cents":9863,"price_currency":"EUR","properties_hash":{"sealed":false,"pokemon_language":"it"}},
     {"quantity":1,"price_cents":9064,"price_currency":"EUR","properties_hash":{"sealed":false,"pokemon_language":"it"}},
     {"quantity":1,"price_cents":12628,"price_currency":"EUR","properties_hash":{"pokemon_language":"en"}},
     {"quantity":0,"price_cents":5000,"price_currency":"EUR","properties_hash":{"pokemon_language":"it"}}
    ]}
    """
    let products = try JSONDecoder().decode([String: [CardTraderClient.Product]].self, from: Data(json.utf8)).values.flatMap { $0 }
    let it = try #require(CardTraderClient.sealedQuote(from: products, language: "it", blueprintID: 1))
    #expect(abs(it.amount - 94.635) < 0.001)   // mediana di 90,64 e 98,63 (l'annuncio con quantità 0 è escluso)
    #expect(CardTraderClient.sealedQuote(from: products, language: "en", blueprintID: 1)?.amount == 126.28)
    #expect(CardTraderClient.sealedQuote(from: products, language: "ja", blueprintID: 1) == nil)
}

@Test func cardTraderIgnoresCheaperListingsInOtherLanguages() throws {
    // Gli annunci inglesi più economici NON devono entrare nel prezzo di una carta italiana.
    let json = """
    {"1":[
     {"quantity":1,"price_cents":1000,"price_currency":"EUR","properties_hash":{"condition":"Near Mint","pokemon_language":"en"}},
     {"quantity":1,"price_cents":1100,"price_currency":"EUR","properties_hash":{"condition":"Near Mint","pokemon_language":"en"}},
     {"quantity":1,"price_cents":1200,"price_currency":"EUR","properties_hash":{"condition":"Near Mint","pokemon_language":"ja"}},
     {"quantity":1,"price_cents":3000,"price_currency":"EUR","properties_hash":{"condition":"Near Mint","pokemon_language":"it"}},
     {"quantity":1,"price_cents":3200,"price_currency":"EUR","properties_hash":{"condition":"Near Mint","pokemon_language":"it"}},
     {"quantity":1,"price_cents":3400,"price_currency":"EUR","properties_hash":{"condition":"Near Mint"}}
    ]}
    """
    let products = try JSONDecoder().decode([String: [CardTraderClient.Product]].self, from: Data(json.utf8)).values.flatMap { $0 }
    let quote = try #require(CardTraderClient.quote(from: products, variant: .holo, language: "it", blueprintID: 1))
    #expect(quote.amount == 31)            // mediana di 30 e 32: solo italiane
    #expect(quote.sampleSize == 2)          // l'annuncio senza lingua è escluso
    #expect(quote.languageNote == "solo annunci in italiano Near Mint: 2 su 6")
}

@Test func ebaySoldAndListingsCountAsSameSourceForCarryOver() {
    #expect(PriceService.sameSource(.ebaySold, .ebayListings))
    #expect(PriceService.sameSource(.cardtrader, .cardtrader))
    #expect(!PriceService.sameSource(.cardtrader, .cardmarket))
}
