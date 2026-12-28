import Foundation

/// Lingua fisica della carta e come ogni fonte la gestisce.
public enum CardLanguage {
    /// Parole che nei titoli eBay identificano la lingua della carta (confronto per parola intera).
    public static let titleKeywords: [String: [String]] = [
        "it": ["ita", "italiano", "italiana", "italian", "italienne", "italienisch"],
        "en": ["eng", "english", "inglese", "englisch", "anglais", "en"],
        "ja": ["jap", "jpn", "japanese", "giapponese", "japanisch", "japonais", "japan", "jp"],
        "fr": ["fra", "fr", "french", "francese", "francais", "français", "französisch"],
        "de": ["ger", "deu", "german", "tedesco", "deutsch", "allemand"],
        "es": ["esp", "spa", "spanish", "spagnolo", "español", "espanol"],
        "pt": ["por", "portuguese", "portoghese", "português", "portugues"],
        "ko": ["kor", "korean", "coreano", "kr"],
        "zh": ["chn", "chinese", "cinese", "chinesisch"],
        "zh-cn": ["chn", "chinese", "cinese", "chinesisch", "simplified", "semplificato", "s-chinese", "schinese"],
        "zh-tw": ["cht", "chinese", "cinese", "chinesisch", "traditional", "tradizionale", "t-chinese", "tchinese", "taiwan"],
    ]

    /// Nomi con cui la lingua può comparire nelle proprietà degli annunci (es. CardTrader).
    public static let names: [String: [String]] = [
        "it": ["it", "ita", "italian", "italiano"],
        "en": ["en", "eng", "english"],
        "ja": ["ja", "jp", "jap", "japanese"],
        "fr": ["fr", "french", "français"],
        "de": ["de", "ger", "german", "deutsch"],
        "es": ["es", "spa", "spanish", "español"],
        "pt": ["pt", "por", "portuguese"],
        "ko": ["ko", "kr", "korean"],
        "zh": ["zh", "cn", "chinese", "zh-cn", "zh-tw"],
        "zh-cn": ["zh-cn", "zhs", "zh-hans", "simplified chinese"],
        "zh-tw": ["zh-tw", "zht", "zh-hant", "traditional chinese"],
    ]

    /// Nome della lingua in italiano, per le note nell'interfaccia.
    public static let italianNames: [String: String] = [
        "it": "italiano", "en": "inglese", "ja": "giapponese", "fr": "francese", "de": "tedesco",
        "es": "spagnolo", "pt": "portoghese", "ko": "coreano", "zh": "cinese",
        "zh-cn": "cinese semplificato", "zh-tw": "cinese tradizionale",
    ]

    public static func matches(propertyValue: String, language: String) -> Bool {
        let value = propertyValue.lowercased()
        return (names[language] ?? [language]).contains(value)
    }

    static func tokens(_ title: String) -> Set<String> {
        Set(title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    /// Il titolo è compatibile con la lingua? Escludiamo i titoli che citano un'altra lingua;
    /// per le lingue diverse dall'inglese richiediamo che la lingua sia scritta nel titolo.
    public static func title(_ title: String, matches language: String) -> Bool {
        let words = tokens(title)
        let own = Set(titleKeywords[language] ?? [language])
        let mentionsOwn = !words.isDisjoint(with: own)
        let mentionsOther = titleKeywords.contains { lang, keys in
            lang != language && !words.isDisjoint(with: Set(keys).subtracting(own))
        }
        if mentionsOther && !mentionsOwn { return false }
        return language == "en" ? true : mentionsOwn
    }
}

/// Quanto una fonte rispetta la lingua della carta.
public enum LanguageSupport: Sendable {
    /// Prezzi solo di carte in quella lingua.
    case exact
    /// Prezzo medio di tutte le lingue (usato solo come ripiego per le carte non inglesi).
    case mixed
    /// La fonte non tratta carte in quella lingua.
    case none
}

extension PriceSourceID {
    public func languageSupport(for language: String) -> LanguageSupport {
        switch self {
        case .cardtrader, .ebaySold, .ebayListings: .exact
        case .cardmarket: language == "en" ? .exact : .mixed
        }
    }

    /// Breve spiegazione per l'interfaccia.
    public func languageNote(for language: String) -> String {
        switch (self, languageSupport(for: language)) {
        case (.cardtrader, _): "annunci nella lingua scelta"
        case (.ebaySold, _), (.ebayListings, _): language == "en" ? "esclusi titoli in altre lingue" : "solo titoli con la lingua indicata"
        case (_, .exact): "carte in inglese"
        case (_, .mixed): "media di tutte le lingue: solo come ripiego"
        case (_, .none): "non vende carte in questa lingua"
        }
    }
}
