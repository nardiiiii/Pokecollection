import Foundation

/// Nomi dei Pokémon in cinese (semplificato e tradizionale) → nome inglese, dai dati aperti di PokeAPI.
/// Serve a confrontare il nome letto su una carta cinese con il catalogo CardTrader (nomi inglesi).
public actor ChineseNames {
    public static let shared = ChineseNames()

    private static let source = URL(string: "https://raw.githubusercontent.com/PokeAPI/pokeapi/master/data/v2/csv/pokemon_species_names.csv")!
    private var map: [String: String]?
    private var simplified: Set<String> = []
    private var traditional: Set<String> = []
    private var loading: Task<Void, Never>?

    private var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "pokemon-species-names.csv")
    }

    /// "喷火龙ex" → "Charizard ex"; "噴火龍VMAX" → "Charizard VMAX". nil se non riconosciuto.
    public func english(for chineseName: String) async -> String? {
        await load()
        guard let map else { return nil }
        let han = String(chineseName.filter { Self.isHan($0) })
        let suffix = chineseName.filter { $0.isASCII && ($0.isLetter || $0 == " ") }.trimmingCharacters(in: .whitespaces)
        guard !han.isEmpty else { return nil }
        // Nome esatto, poi il nome più lungo contenuto (es. "小霞的鲤鱼王" contiene "鲤鱼王").
        let english = map[han] ?? map.filter { han.contains($0.key) && $0.key.count >= 2 }
            .max { $0.key.count < $1.key.count }?.value
        guard let english else { return nil }
        return suffix.isEmpty ? english : "\(english) \(suffix)"
    }

    /// "zh-cn" o "zh-tw" in base a quale versione del nome corrisponde (se si capisce).
    public func variant(of chineseName: String) async -> String? {
        await load()
        let han = String(chineseName.filter { Self.isHan($0) })
        if simplified.contains(where: { han.contains($0) }) && !traditional.contains(where: { han.contains($0) }) { return "zh-cn" }
        if traditional.contains(where: { han.contains($0) }) && !simplified.contains(where: { han.contains($0) }) { return "zh-tw" }
        return nil
    }

    public static func isHan(_ c: Character) -> Bool {
        c.unicodeScalars.contains { (0x4E00...0x9FFF).contains(Int($0.value)) || (0x3400...0x4DBF).contains(Int($0.value)) }
    }

    private func load() async {
        if map != nil { return }
        if let loading { await loading.value; return }
        let task = Task {
            var data = try? Data(contentsOf: cacheURL)
            if data == nil, let (downloaded, _) = try? await URLSession.shared.data(from: Self.source) {
                data = downloaded
                try? downloaded.write(to: cacheURL)
            }
            guard let data, let text = String(data: data, encoding: .utf8) else { return }
            // Colonne: pokemon_species_id, local_language_id, name, genus. 4 = cinese tradizionale, 12 = semplificato, 9 = inglese.
            var english: [String: String] = [:]
            var chinese: [(id: String, lang: String, name: String)] = []
            for line in text.split(separator: "\n").dropFirst() {
                let cols = line.split(separator: ",", omittingEmptySubsequences: false)
                guard cols.count >= 3 else { continue }
                let id = String(cols[0]), lang = String(cols[1]), name = String(cols[2])
                if lang == "9" { english[id] = name }
                else if lang == "4" || lang == "12" { chinese.append((id, lang, name)) }
            }
            var result: [String: String] = [:]
            var simp: Set<String> = [], trad: Set<String> = []
            for entry in chinese {
                guard let en = english[entry.id] else { continue }
                result[entry.name] = en
                if entry.lang == "12" { simp.insert(entry.name) } else { trad.insert(entry.name) }
            }
            // Nomi identici nelle due scritture non aiutano a distinguerle.
            let shared = simp.intersection(trad)
            self.finish(map: result, simplified: simp.subtracting(shared), traditional: trad.subtracting(shared))
        }
        loading = task
        await task.value
    }

    private func finish(map: [String: String], simplified: Set<String>, traditional: Set<String>) {
        self.map = map
        self.simplified = simplified
        self.traditional = traditional
    }
}
