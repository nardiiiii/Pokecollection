import Foundation

/// Sotto-collezioni di ristampe "Classic Collection".
///
/// Su TCGdex sono un set separato (es. "30th-c") numerato 001-030, ma sulla carta è stampato
/// il numero ORIGINALE (es. Gengar "94/102") e fisicamente fanno parte del set principale.
/// Qui le riagganciamo al set principale con il numero stampato.
/// Fonte numeri: serebii.net/card/30thcelebration (H1-H30), verificato con Gengar 94/102.
public enum ClassicCollections {
    public struct Subset: Sendable {
        public var subsetID: String
        public var parentID: String
        /// Nome del set principale per lingua del catalogo.
        public var parentNames: [String: String]
        /// Numero stampato per localId TCGdex.
        public var printedNumbers: [String: String]
        /// Posizione ufficiale nella Classic Collection per localId TCGdex (CC1, CC2…).
        public var officialOrder: [String: Int] = [:]
    }

    public static let all: [Subset] = [
        Subset(subsetID: "30th-c", parentID: "30th",
               parentNames: ["en": "30th Celebration", "it": "30° Anniversario"], printedNumbers: [
            "001": "4/102",    // Charizard
            "002": "5/109",    // Delcatty
            "003": "11/113",   // Metagross δ
            "004": "11/101",   // Genesect EX
            "005": "18/132",   // Misty
            "006": "19/109",   // Dark Tyranitar
            "007": "25/111",   // Sneasel
            "008": "33/181",   // Pikachu & Zekrom GX
            "009": "41/122",   // Greninja BREAK
            "010": "43/146",   // Uxie
            "011": "47/127",   // Crobat G
            "012": "50/185",   // Raikou
            "013": "57/111",   // Buzzwole GX
            "014": "58/102",   // Pikachu
            "015": "69/132",   // Erika's Jigglypuff
            "016": "85/124",   // Rayquaza EX
            "017": "89/149",   // Solgaleo GX
            "018": "94/102",   // Gengar
            "019": "99/102",   // Darkrai & Cresselia LEGEND (sopra)
            "020": "100/102",  // Darkrai & Cresselia LEGEND (sotto)
            "021": "101/101",  // N
            "022": "106/106",  // Palkia Lv.X
            "023": "106/160",  // M Gardevoir EX
            "024": "106/105",  // Shining Celebi
            "025": "108/115",  // Scizor ex
            "026": "114/264",  // Mew VMAX
            "027": "123/172",  // Arceus VSTAR
            "028": "138/202",  // Zacian V
            "029": "149/147",  // Lugia
            "030": "203/193",  // Magikarp
        ], officialOrder: [
            // Ordine ufficiale CC1–CC30 (cronologico per set originale), confrontato su limitlesstcg.com/cards/30C
            // e serebii.net/card/30thcelebration: Pikachu e Charizard del Set Base per primi, Magikarp per ultimo.
            "014": 1, "001": 2, "005": 3, "015": 4, "007": 5, "024": 6,
            "029": 7, "002": 8, "006": 9, "025": 10, "003": 11, "022": 12,
            "010": 13, "011": 14, "018": 15, "019": 16, "020": 17, "021": 18,
            "016": 19, "004": 20, "023": 21, "009": 22, "017": 23, "013": 24,
            "008": 25, "028": 26, "012": 27, "026": 28, "027": 29, "030": 30,
        ]),
    ]

    /// Ristampa → (set principale, nome localizzato, numero e totale stampati).
    public static func physicalInfo(forCardID cardID: String, language: String)
        -> (setID: String, setName: String, number: String, total: Int?)? {
        guard let subset = all.first(where: { cardID.hasPrefix($0.subsetID + "-") }),
              let printed = printedNumber(forCardID: cardID) else { return nil }
        let parts = printed.split(separator: "/").map(String.init)
        return (subset.parentID, subset.parentNames[language] ?? subset.parentNames["en"] ?? subset.parentID,
                parts[0], parts.count > 1 ? Int(parts[1]) : nil)
    }

    public static func subset(forSubsetID id: String) -> Subset? { all.first { $0.subsetID == id } }

    /// Posizione di una ristampa nella sua Classic Collection ("30th-c-018" → 18), nil per le carte normali.
    /// Ufficialmente le ristampe sono una sotto-serie che viene dopo il set principale, anche se portano
    /// il numero della carta originale (es. Gengar 94/102).
    public static func classicIndex(forCardID cardID: String) -> Int? {
        guard let subset = all.first(where: { cardID.hasPrefix($0.subsetID + "-") }) else { return nil }
        let localId = String(cardID.dropFirst(subset.subsetID.count + 1))
        return subset.officialOrder[localId] ?? (Int(localId).map { $0 + 1000 })
    }
    public static func subset(forParentID id: String) -> Subset? { all.first { $0.parentID == id } }

    /// Id del set "fisico" a cui appartiene una carta (es. "30th-c-018" → "30th").
    public static func parentSetID(forCardID cardID: String) -> String? {
        all.first { cardID.hasPrefix($0.subsetID + "-") }?.parentID
    }

    /// Numero stampato sulla carta, es. "30th-c-018" → "94/102". Nil per le carte normali.
    public static func printedNumber(forCardID cardID: String) -> String? {
        guard let subset = all.first(where: { cardID.hasPrefix($0.subsetID + "-") }) else { return nil }
        let localId = String(cardID.dropFirst(subset.subsetID.count + 1))
        return subset.printedNumbers[localId]
    }
}

extension CardSummary {
    /// Numero da mostrare: quello stampato se diverso dal catalogo, altrimenti il localId.
    public var displayNumber: String {
        ClassicCollections.printedNumber(forCardID: id) ?? localId
    }
}

extension TCGdexCard {
    public var printedNumber: String? { ClassicCollections.printedNumber(forCardID: id) }
}
