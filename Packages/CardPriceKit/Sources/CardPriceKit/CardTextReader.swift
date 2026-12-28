import CoreImage
import Foundation
import Vision

/// Legge una foto di una carta Pokémon con Vision (l'OCR di Apple, sul dispositivo):
/// 1. trova i bordi della carta e la raddrizza (prospettiva);
/// 2. riconosce il testo in modalità accurata;
/// 3. prende il nome nella fascia in alto e il numero "020/189" nella fascia in basso.
public enum CardTextReader {
    public struct Line: Sendable, Hashable {
        public var text: String
        /// Posizione sulla carta raddrizzata, 0 = bordo superiore, 1 = inferiore.
        public var top: Double
        public var bottom: Double
        /// Letta dalla fascia ingrandita (più affidabile per il numero).
        public var fromStrip = false
        public var height: Double { bottom - top }
    }

    /// - Parameter liveHints: testi letti dal vivo dalla fotocamera prima dello scatto (numeri, sigle):
    ///   contano come "voti" in più per il numero.
    public static func read(_ image: CGImage, liveHints: [String] = [], debug: Bool = false) async -> ScannedCard {
        let latin = ["it-IT", "en-US", "fr-FR", "de-DE", "es-ES", "pt-BR"]
        // Più ritagli: carta trovata dai bordi + zona centrale della foto (se i bordi sono sbagliati).
        var crops: [CGImage] = []
        // Bordi trovati → carta raddrizzata; altrimenti la foto intera (es. scansione o foto già ritagliata).
        crops.append(straightenedCard(image) ?? image)
        if let center = centerCrop(image) { crops.append(center) }

        var lines: [Line] = []
        var names: [String] = []
        for crop in crops {
            // Testo intero + fascia bassa (numero, sigla) ingrandita + fascia alta (nome) ingrandita.
            let full = recognize(crop, languages: latin)
            let top = recognizeStrip(crop, from: 0, to: 0.16, scale: 2, languages: latin)
            let bottom = recognizeStrip(crop, from: 0.85, to: 1, scale: 3, languages: latin)
            lines += full + top + bottom
            if let name = name(from: full + top) { names.append(name) }
        }
        // Letture dal vivo: ognuna conta una volta sola (lo stesso testo si ripete in ogni fotogramma).
        lines += Set(liveHints).map { Line(text: $0, top: 0.95, bottom: 0.97, fromStrip: false) }
        if debug { for l in lines { print(String(format: "   [%.2f %@] %@", l.top, l.fromStrip ? "S" : " ", l.text)) } }

        var scan = parse(lines)
        // Nome: quello letto più volte (a parità, il più lungo).
        let counted = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
        if let best = counted.max(by: { ($0.value, $0.key.count) < ($1.value, $1.key.count) }) {
            scan.name = best.key
            scan.alternativeNames = counted.keys.filter { $0 != best.key }
        }
        // Nessun nome con l'alfabeto latino: forse è giapponese.
        // Le carte europee recenti hanno la sigla con la lingua (es. "PRE IT"): lì non serve controllare.
        let europeanCode = scan.setCode != nil && !(scan.language ?? "").hasPrefix("zh") && scan.language != "ja"
        if !europeanCode, let card = crops.first {
            let japanese = recognize(card, languages: ["ja-JP", "en-US"])
            let text = japanese.map(\.text).joined()
            let kana = text.unicodeScalars.filter(isKana).count
            let han = text.filter(ChineseNames.isHan).count
            // Servono molti caratteri asiatici, più delle lettere latine: su una carta europea l'OCR giapponese
            // può "inventare" qualche kana tra disegni e simboli, ma il testo resta quasi tutto latino.
            let latin = text.filter { $0.isASCII && $0.isLetter }.count
            let asian = kana + han
            let mostlyAsian = asian >= 15 && asian > latin
            let isJapanese = mostlyAsian && kana >= 5 && Double(kana) >= Double(han) * 0.15
            if isJapanese {
                let jaScan = parse(japanese)
                scan.language = "ja"
                scan.name = jaScan.name
                if scan.number == nil { scan.number = jaScan.number; scan.total = jaScan.total }
            } else if mostlyAsian, han >= 10, let chinese = readChinese(card, japaneseLines: japanese) {
                // Carta cinese: caratteri cinesi senza kana giapponesi.
                scan.language = chinese.language
                scan.name = chinese.name
                scan.alternativeNames = []
                if let code = chinese.setCode { scan.setCode = code }
                scan.alternativeSetCodes = chinese.alternativeCodes
                if scan.number == nil { scan.number = chinese.number; scan.total = chinese.total }
            }
        }
        return scan
    }

    // MARK: - Carte cinesi

    struct ChineseRead {
        var language: String
        var name: String?
        var setCode: String?
        var alternativeCodes: [String] = []
        var number: String?
        var total: String?
    }

    /// Si attiva solo se nella carta ci sono caratteri cinesi (le carte europee non passano mai di qui).
    static func readChinese(_ card: CGImage, japaneseLines: [Line]) -> ChineseRead? {
        let hanCount = japaneseLines.reduce(0) { $0 + $1.text.filter(ChineseNames.isHan).count }
        guard hanCount >= 4 else { return nil }
        let languages = ["zh-Hans", "zh-Hant", "en-US"]
        let lines = recognize(card, languages: languages)
            + recognizeStrip(card, from: 0, to: 0.16, scale: 2, languages: languages)
            + recognizeStrip(card, from: 0.85, to: 1, scale: 3, languages: ["en-US"])
        // Nome: il testo cinese più grande nella fascia alta (escluse parole come "基础", "1阶进化").
        let ignored = ["基础", "基礎", "进化", "進化", "训练家", "訓練家", "物品", "支援者", "竞技场", "競技場", "能量", "宝可梦", "寶可夢"]
        let name = lines
            .filter { $0.top < 0.22 && $0.text.filter(ChineseNames.isHan).count >= 2 }
            .map { line -> (Line, String) in
                var text = line.text
                for word in ignored { text = text.replacingOccurrences(of: word, with: "") }
                // Tieni caratteri cinesi e suffissi tipo "ex", "V", "VMAX", "GX".
                text = String(text.filter { ChineseNames.isHan($0) || ($0.isASCII && $0.isLetter) })
                text = text.replacingOccurrences(of: #"^(HP|PS)"#, with: "", options: .regularExpression)
                return (line, text)
            }
            .filter { $0.1.filter(ChineseNames.isHan).count >= 2 }
            .max { $0.0.height < $1.0.height }?.1
        let parsed = parse(lines.filter { $0.top > 0.7 || $0.fromStrip })
        let codes = simplifiedChineseCodes(in: lines)
        let setCode = codes.first ?? chineseSetCode(in: lines)
        let language = !codes.isEmpty ? "zh-cn" : (chineseVariant(of: lines) ?? "zh")
        return ChineseRead(language: language, name: name, setCode: setCode, alternativeCodes: Array(codes.dropFirst()),
                           number: parsed.number, total: parsed.total)
    }

    /// Sigle del cinese semplificato lette (anche storpiate: "CSVSC", "CS/5C", "CsVSC" → "CSV5C"),
    /// dalla più frequente.
    static func simplifiedChineseCodes(in lines: [Line]) -> [String] {
        var votes: [String: Int] = [:]
        for line in lines where line.top > 0.8 {
            for token in line.text.split(whereSeparator: { $0 == " " || $0 == "|" }) {
                if let code = normalizeSimplifiedCode(String(token)) { votes[code, default: 0] += 1 }
            }
        }
        return votes.sorted { $0.value > $1.value }.map(\.key)
    }

    static func normalizeSimplifiedCode(_ raw: String) -> String? {
        var t = Array(raw.uppercased().replacingOccurrences(of: "/", with: "V").filter { $0.isLetter || $0.isNumber || $0 == "." })
        guard t.count >= 4, t.count <= 9, t[0] == "C", t[1] == "S" || t[1] == "B" else { return nil }
        if t.last == "C" { t.removeLast() }
        // Dalla fine: cifre (con le lettere che l'OCR scambia per cifre), poi le lettere della sigla.
        var digits: [Character] = []
        var index = t.count - 1
        let fix: [Character: Character] = ["S": "5", "O": "0", "I": "1", "L": "1", "Z": "2"]
        while index >= 2 {
            let c = t[index]
            if c.isNumber || c == "." { digits.insert(c, at: 0) }
            else if let d = fix[c], index > 2 || t[index - 1].isNumber { digits.insert(d, at: 0) }
            else { break }
            index -= 1
        }
        guard digits.contains(where: \.isNumber), digits.first != "." else { return nil }
        let letters = String(t[0...index])
        guard letters.allSatisfy(\.isLetter), letters.count <= 5 else { return nil }
        return letters + String(digits) + "C"
    }

    /// Sigla del set sulle carte cinesi: semplificato "CSV7C", "CBB1C", "CS4.5C"; tradizionale "SV9", "SV7a", "SC2a".
    static func chineseSetCode(in lines: [Line]) -> String? {
        // Il semplificato è stampato anche in minuscolo ("csv5C").
        let simplified = #"(?<![A-Za-z])([cC][sSbB][a-zA-Z]{0,3}\d{1,2}(?:\.\d)?[a-zA-Z]?)(?![A-Za-z0-9])"#
        for line in lines where line.top > 0.8 {
            if let range = line.text.range(of: simplified, options: .regularExpression) {
                // "csv5C" → "CSV5C"; la "a/b/c" di sottoserie resta minuscola solo se non è la C finale.
                return String(line.text[range]).uppercased()
            }
        }
        for line in lines where line.top > 0.8 {
            if let range = line.text.range(of: #"\b(S[VCM]?\d{1,2}[a-zA-Z]?)\b"#, options: .regularExpression) {
                return String(line.text[range])
            }
        }
        return nil
    }

    /// Semplificato o tradizionale, dai caratteri che si scrivono diversi (龙/龍, 电/電, 宝/寶...).
    static func chineseVariant(of lines: [Line]) -> String? {
        let simplified = Set("龙电宝鸟虫马鱼贝兽龟叶云风灵门东战斗击伤气对这个为从会时进础练种类场击术绿黄红蓝铁钢冰飞")
        let traditional = Set("龍電寶鳥蟲馬魚貝獸龜葉雲風靈門東戰鬥擊傷氣對這個為從會時進礎練種類場擊術綠黃紅藍鐵鋼飛")
        let text = lines.map(\.text).joined()
        let s = text.filter { simplified.contains($0) }.count
        let t = text.filter { traditional.contains($0) }.count
        if s >= 2 && s > t * 2 { return "zh-cn" }
        if t >= 2 && t > s * 2 { return "zh-tw" }
        return nil
    }

    /// Zona centrale della foto con le proporzioni di una carta (dove sta la cornice guida), con margine.
    static func centerCrop(_ image: CGImage) -> CGImage? {
        let w = Double(image.width), h = Double(image.height)
        var cropW = w * 0.8
        var cropH = cropW * 88 / 63
        if cropH > h * 0.95 { cropH = h * 0.95; cropW = cropH * 63 / 88 }
        let rect = CGRect(x: (w - cropW) / 2, y: (h - cropH) / 2, width: cropW, height: cropH)
        // Se la foto è già quasi solo la carta, non serve.
        guard cropW < w * 0.95 || cropH < h * 0.9 else { return nil }
        return image.cropping(to: rect.integral)
    }

    // MARK: - Ritaglio

    /// Trova il rettangolo della carta (proporzioni 63×88) e lo raddrizza.
    static func straightenedCard(_ image: CGImage) -> CGImage? {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.6
        request.maximumAspectRatio = 0.85
        request.minimumSize = 0.25
        request.minimumConfidence = 0.6
        request.quadratureTolerance = 25
        request.maximumObservations = 1
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil, let rect = request.results?.first else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        func point(_ p: CGPoint) -> CIVector { CIVector(x: p.x * size.width, y: p.y * size.height) }
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(point(rect.topLeft), forKey: "inputTopLeft")
        filter.setValue(point(rect.topRight), forKey: "inputTopRight")
        filter.setValue(point(rect.bottomLeft), forKey: "inputBottomLeft")
        filter.setValue(point(rect.bottomRight), forKey: "inputBottomRight")
        guard var output = filter.outputImage else { return nil }
        // Carta inquadrata di lato: la mettiamo in verticale.
        if output.extent.width > output.extent.height { output = output.oriented(.right) }
        return CIContext().createCGImage(output, from: output.extent)
    }

    // MARK: - OCR

    /// Ritaglia una fascia orizzontale della carta (from/to: 0 = alto, 1 = basso), la ingrandisce e la rilegge.
    static func recognizeStrip(_ image: CGImage, from: Double, to: Double, scale: Double, languages: [String]) -> [Line] {
        let h = Double(image.height)
        let input = CIImage(cgImage: image)
        // CoreImage ha l'origine in basso.
        let crop = input.cropped(to: CGRect(x: 0, y: h * (1 - to), width: Double(image.width), height: h * (to - from)))
            .transformed(by: CGAffineTransform(translationX: 0, y: -h * (1 - to)))
        guard let filter = CIFilter(name: "CILanczosScaleTransform") else { return [] }
        filter.setValue(crop, forKey: kCIInputImageKey)
        filter.setValue(scale, forKey: kCIInputScaleKey)
        filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
        // Più contrasto: aiuta con riflessi e scritte chiare su sfondo olografico.
        guard var output = filter.outputImage else { return [] }
        output = output.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.3, kCIInputSaturationKey: 0])
        guard let strip = CIContext().createCGImage(output, from: output.extent) else { return [] }
        return recognize(strip, languages: languages).map { line in
            Line(text: line.text, top: from + line.top * (to - from), bottom: from + line.bottom * (to - from), fromStrip: true)
        }
    }

    static func recognize(_ image: CGImage, languages: [String]) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false   // i nomi Pokémon non sono parole del dizionario
        request.recognitionLanguages = languages
        request.minimumTextHeight = 0.012
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox   // origine in basso a sinistra
            return Line(text: text, top: 1 - box.maxY, bottom: 1 - box.minY)
        }
    }

    // MARK: - Interpretazione

    public static func parse(_ lines: [Line]) -> ScannedCard {
        var scan = ScannedCard()
        // Sigla del set + lingua stampate in basso (carte dal 2023): "PRE IT", "PAL EN", "MEP IT 117".
        let codeRegex = try? NSRegularExpression(
            pattern: #"(?:^|[^A-Za-z])([A-Z]{2,4})\s?(EN|IT|DE|FR|ES|PT)(?:\s?([0-9OIL]{1,3}))?(?:[^A-Za-z0-9]|$)"#)
        var codeVotes: [String: Int] = [:]
        var promoNumberVotes: [String: Int] = [:]
        for line in lines where line.top > 0.8 && line.text.count <= 16 {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            guard let match = codeRegex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let code = Range(match.range(at: 1), in: text), let lang = Range(match.range(at: 2), in: text) else { continue }
            let key = "\(text[code])|\(text[lang].lowercased())"
            codeVotes[key, default: 0] += 1
            if let n = Range(match.range(at: 3), in: text) { promoNumberVotes[fixDigits(String(text[n])), default: 0] += 1 }
        }
        if let best = codeVotes.max(by: { $0.value < $1.value }) {
            let parts = best.key.split(separator: "|")
            scan.setCode = String(parts[0])
            scan.language = String(parts[1])
        }

        // Numero: tutti quelli letti nella fascia bassa, vince il più frequente (le letture ingrandite valgono doppio).
        var votes: [String: (number: String, total: String?, score: Int)] = [:]
        for line in lines {
            guard let (number, total) = collectorNumber(in: line.text) else { continue }
            // Fuori dalla fascia bassa accettiamo solo il formato con la barra (es. "020/189"), più specifico.
            if !(line.top > 0.7 || line.fromStrip) && total == nil { continue }
            let cleanTotal = number.contains(where: \.isLetter) ? nil : total
            let key = "\(CardTraderClient.trimNumber(number))/\(cleanTotal.map(CardTraderClient.trimNumber) ?? "")"
            votes[key, default: (number, cleanTotal, 0)].score += (line.fromStrip || line.top > 0.7) ? 2 : 1
        }
        // Promo nuove: numero senza barra accanto alla sigla ("MEP IT 117") o da solo sotto.
        for (number, count) in promoNumberVotes { votes["\(number)/", default: (number, nil, 0)].score += 2 * count }
        if votes.isEmpty, scan.setCode != nil {
            for line in lines where line.top > 0.85 {
                let t = line.text.trimmingCharacters(in: .whitespaces)
                if t.count <= 3, t.allSatisfy(\.isNumber) { votes["\(t)/", default: (t, nil, 0)].score += 1 }
            }
        }
        let ranked = votes.values.sorted { $0.score > $1.score }
        if let best = ranked.first {
            scan.number = best.number
            scan.total = best.total
            scan.alternativeNumbers = ranked.dropFirst().prefix(2).map { ScannedCard.Number(number: $0.number, total: $0.total) }
        }
        scan.name = name(from: lines.filter { !$0.fromStrip })
        if scan.language == nil { scan.language = language(of: lines) }
        return scan
    }

    /// "PRE IT", "MEP EN 117": sigla del set con lingua (per i suggerimenti dal vivo).
    public static func looksLikeSetCode(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        return t.count <= 16 && t.range(of: #"(?:^|[^A-Za-z])[A-Z]{2,4}\s?(EN|IT|DE|FR|ES|PT)(?:\s?\d{1,3})?(?:[^A-Za-z0-9]|$)"#,
                                        options: .regularExpression) != nil
    }

    /// Nome: il testo più grande nella fascia alta (escluse parole come BASE, FASE 1, PS 120).
    static func name(from lines: [Line]) -> String? {
        // La riga "Evolve da…" sotto il nome non è il nome.
        let evolution = #"(?i)^\s*(evolves? from|evolve da|si evolve da|entwickelt ?sich aus|évolue de|evolue de|evoluciona de|evolui de)"#
        let candidates = lines
            .filter { $0.top < 0.22 && $0.text.range(of: evolution, options: .regularExpression) == nil }
            .map { ($0, cleanName($0.text)) }
            .filter { isPlausibleName($0.1) }
        return candidates.max { a, b in a.0.height < b.0.height }?.1
    }

    /// "020/189", "TG05/TG30", "GG01/GG70", "SV045/SV122", "SWSH020", "SVP 117".
    public static func collectorNumber(in rawText: String) -> (String, String?)? {
        let text = rawText.uppercased()
        let pattern = #"([A-Z]{0,4}[0-9OIL]{1,3})\s?/\s?([A-Z]{0,4}[0-9OIL]{2,3})"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text) {
            let number = fixDigits(String(text[a])), total = fixDigits(String(text[b]))
            // Scarta letture assurde (es. date "2023/2024" o "0/0").
            if number.contains(where: \.isNumber), total.contains(where: \.isNumber) {
                return (number, total.filter(\.isNumber).isEmpty ? nil : String(total.drop { $0.isLetter }))
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"\b(SWSH|SVP|SMP|SM|XY|BW|DP|HGSS|MEP|SVE)\s?([0-9OIL]{2,3})\b"#),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text) {
            let prefix = String(text[a])
            let digits = fixDigits(String(text[b]))
            // I promo SV/MEP su TCGdex sono numerati solo con le cifre; SWSH/SM/XY col prefisso.
            return (["SVP", "MEP", "SVE"].contains(prefix) ? digits : prefix + digits, nil)
        }
        return nil
    }

    /// Lettere scambiate per cifre nella parte numerica: O→0, I/L→1 (solo in coda, il prefisso resta).
    static func fixDigits(_ token: String) -> String {
        let letters = token.prefix { $0.isLetter && !"OIL".contains($0) }
        let rest = token.dropFirst(letters.count).map { c -> Character in
            switch c { case "O": "0"; case "I", "L": "1"; default: c }
        }
        return String(letters) + String(rest)
    }

    static let ignoredWords: Set<String> = [
        "BASE", "BASIC", "FASE", "STAGE", "PS", "HP", "PV", "KP", "TRAINER", "ALLENATORE", "STRUMENTO", "ITEM",
        "SUPPORTER", "AIUTO", "ENERGIA", "ENERGY", "STADIO", "STADIUM", "EVOLVE", "EVOLVES", "EVOLUZIONE", "TERA",
        "BASIS", "PHASE", "NIVEAU", "BÁSICO", "BASICO", "DRESSEUR", "TRAINERIN", "ENTRENADOR", "TREINADOR",
        "POKÉMON", "POKEMON", "TERAKRISTALL", "TERASTAL", "TERACRISTAL", "TÉRACRISTAL", "GIGANTAMAX", "DYNAMAX",
        "TOOL", "ATTREZZO", "OBJET", "OBJETO", "ARTEFAKT", "1", "2",
    ]

    static func isPlausibleName(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3, trimmed.count <= 32, trimmed.filter(\.isLetter).count >= 3 else { return false }
        if collectorNumber(in: trimmed) != nil { return false }
        let digits = trimmed.filter(\.isNumber).count
        return digits <= trimmed.count / 3
    }

    /// Toglie "PS 120", "HP120", "BASE", "FASE 1" ecc. dal testo letto.
    static func cleanName(_ text: String) -> String {
        var words = text.split(separator: " ").map(String.init)
        words.removeAll { word in
            let upper = word.uppercased()
            if ignoredWords.contains(upper) || word.allSatisfy(\.isNumber) { return true }
            // Pezzi illeggibili: "w320O", "@X" (simboli e PS letti male).
            if word.contains(where: { !($0.isLetter || "'’-.&:".contains($0)) }) { return true }
            // "HP120", "PS70", "KP 90"
            return upper.range(of: #"^(HP|PS|PV|KP)\d+$"#, options: .regularExpression) != nil
        }
        return words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    /// Lingua della carta dalle parole tipiche (debolezza, retreat, schwäche...).
    static func language(of lines: [Line]) -> String? {
        let words = Set(lines.flatMap { line in
            line.text.lowercased().split { !$0.isLetter }.map(String.init)
        })
        let keywords: [String: [String]] = [
            "it": ["debolezza", "resistenza", "ritirata", "fase", "evolve", "allenatore", "strumento", "aiuto", "illustratore"],
            "en": ["weakness", "resistance", "retreat", "stage", "basic", "evolves", "trainer", "illus", "item"],
            "fr": ["faiblesse", "résistance", "retraite", "niveau", "pv", "dresseur", "évolue"],
            "de": ["schwäche", "resistenz", "rückzug", "phase", "kp", "basis", "entwickelt"],
            "es": ["debilidad", "resistencia", "retirada", "básico", "evoluciona", "entrenador"],
            "pt": ["fraqueza", "resistência", "recuo", "básico", "evolui", "treinador"],
        ]
        let scores = keywords.mapValues { $0.filter(words.contains).count }
        guard let best = scores.max(by: { $0.value < $1.value }), best.value > 0 else { return nil }
        return best.key
    }

    static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        (0x3040...0x30FF).contains(Int(scalar.value))
    }
}
