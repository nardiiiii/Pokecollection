@testable import CardPriceKit
import Testing

@Test func readsCollectorNumbers() {
    #expect(CardTextReader.collectorNumber(in: "020/189*")! == ("020", "189"))
    #expect(CardTextReader.collectorNumber(in: "O25 / 165")! == ("025", "165"))
    #expect(CardTextReader.collectorNumber(in: "TG05/TG30")?.0 == "TG05")
    #expect(CardTextReader.collectorNumber(in: "SWSH020")?.0 == "SWSH020")
    #expect(CardTextReader.collectorNumber(in: "SVP 117")?.0 == "117")
    #expect(CardTextReader.collectorNumber(in: "Pikachu") == nil)
}

@Test func cleansScannedNames() {
    #expect(CardTextReader.cleanName("Nachtara @X") == "Nachtara")
    #expect(CardTextReader.cleanName("Charizard PS 330") == "Charizard")
    #expect(CardTextReader.cleanName("Ectoplasma VMAX w320O") == "Ectoplasma VMAX")
}

@Test func setCodeAndLanguageFromBottomLine() {
    let scan = CardTextReader.parse([
        .init(text: "Umbreon ex", top: 0.04, bottom: 0.08),
        .init(text: "is Knocked Out, your opponent takes 3", top: 0.9, bottom: 0.92),
        .init(text: "PRE IT", top: 0.94, bottom: 0.96),
        .init(text: "161/131", top: 0.95, bottom: 0.97),
    ])
    #expect(scan.setCode == "PRE" && scan.language == "it" && scan.number == "161" && scan.total == "131")
}

@Test func nameSimilarityToleratesOCRErrors() {
    #expect(CardMatcher.similarity("CharizardVMAx", "Charizard VMAX") > 0.95)
    #expect(CardMatcher.similarity("Charizarb", "Charizard") > 0.85)
    #expect(CardMatcher.similarity("Pikachu", "Dartrix") < 0.4)
}
