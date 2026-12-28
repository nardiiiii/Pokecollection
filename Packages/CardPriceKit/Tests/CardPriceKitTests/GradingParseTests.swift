@testable import CardPriceKit
import Testing

@Test func parsesGradingFromListingDescriptions() {
    let cases: [(String, String, String)] = [
        ("[PSA 10.0 Gem-Mint]", "PSA", "10"), ("Graad 9,5", "GRAAD", "9.5"), ("Bgs9 sub 9-9-9.5-9.5", "BGS", "9"),
        ("Beckett 9.5", "BGS", "9.5"), ("[AiGrad 9.0]", "AI Grading", "9"), ("Prezzi bassi sempre - PSA 9", "PSA", "9"),
    ]
    for (text, company, grade) in cases {
        let g = CardTraderClient.parseGrading(text)
        #expect(g?.company == company && CardTraderClient.normalizedGrade(g?.grade ?? "") == grade, "\(text)")
    }
    #expect(CardTraderClient.parseGrading("Sealed con Pellicola Esterna") == nil)
}

@Test func marketValueUsesPercentileOrMedian() {
    // Pochi annunci: mediana.
    #expect(CardTraderClient.marketValue([1, 2, 3]).value == 2)
    // 9 annunci: posizione 2 → terzo prezzo.
    #expect(CardTraderClient.marketValue([1, 2, 3, 4, 5, 6, 7, 8, 9]).value == 3)
    // 10 annunci: posizione 2,25 → interpolato.
    #expect(abs(CardTraderClient.marketValue([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]).value - 3.25) < 0.001)
}
