import Foundation
import Observation
import SwiftData

/// Profili della collezione (es. "Principale" e "Doppioni"): ognuno ha il suo archivio separato
/// di carte, sigillati, spese e storico. Impostazioni, widget e catalogo sono in comune.
@Observable
final class ProfileStore {
    static let shared = ProfileStore()

    /// Collezione personale oppure Scalper (compra-vendita: tiene traccia di vendite e guadagni).
    /// Si sceglie alla creazione e non si può più cambiare.
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case collection, scalper
        var id: String { rawValue }
        var title: String { self == .collection ? "Collezione" : "Scalper" }
        var icon: String { self == .collection ? "square.stack.3d.up.fill" : "dollarsign.arrow.circlepath" }
        var explanation: String {
            self == .collection
                ? "La tua collezione personale: valore, set da completare, Pokédex."
                : "Per comprare e rivendere: segni le carte vendute e vedi incassi e guadagno reale."
        }
    }

    struct Profile: Codable, Identifiable, Hashable {
        var id: String
        var name: String
        var emoji: String
        var kind: Kind = .collection

        init(id: String, name: String, emoji: String, kind: Kind = .collection) {
            self.id = id; self.name = name; self.emoji = emoji; self.kind = kind
        }

        // I profili salvati prima dei tipi non hanno "kind": sono collezioni.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            emoji = try c.decode(String.self, forKey: .emoji)
            kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .collection
        }
    }

    var isScalper: Bool { current.kind == .scalper }

    /// Il profilo di sempre: usa l'archivio che l'app aveva già (nessun dato si sposta).
    static let mainID = "main"
    static let emojis = [
        "⭐️", "🔁", "🎁", "📦", "💎", "🔥", "⚡️", "🌊", "🌿", "🧪", "🏆", "❤️",
        "💰", "💸", "🏷️", "📈", "🛒", "🤝", "🃏", "🎴", "👑", "🐉", "🦊", "🐱",
        "⚾️", "🎯", "🧳", "🗃️", "🔒", "🌙", "☀️", "🌈", "🍀", "🎮", "🚀", "🐣",
    ]

    private(set) var profiles: [Profile] {
        didSet { save() }
    }
    var currentID: String {
        didSet { UserDefaults.standard.set(currentID, forKey: "currentProfile") }
    }
    var current: Profile { profiles.first { $0.id == currentID } ?? profiles[0] }

    @ObservationIgnored private var containers: [String: ModelContainer] = [:]

    static let schema: [any PersistentModel.Type] = [
        OwnedCard.self, CardPriceSnapshot.self, PortfolioSnapshot.self, Expense.self, SealedItem.self, SealedPriceSnapshot.self,
        Sale.self,
    ]

    private init() {
        let saved = UserDefaults.standard.data(forKey: "profiles")
            .flatMap { try? JSONDecoder().decode([Profile].self, from: $0) } ?? []
        profiles = saved.isEmpty ? [Profile(id: Self.mainID, name: "Principale", emoji: "⭐️")] : saved
        let id = UserDefaults.standard.string(forKey: "currentProfile") ?? Self.mainID
        currentID = saved.contains { $0.id == id } || id == Self.mainID ? id : Self.mainID
    }

    // MARK: - Archivi

    /// Archivio del profilo. Il principale è il file di sempre ("default.store").
    func container(for id: String) -> ModelContainer {
        if let cached = containers[id] { return cached }
        let url = Self.storeURL(for: id)
        let configuration = ModelConfiguration(url: url)
        let container = (try? ModelContainer(for: Schema(Self.schema), configurations: configuration))
            ?? (try! ModelContainer(for: Schema(Self.schema), configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        containers[id] = container
        return container
    }

    static func storeURL(for id: String) -> URL {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: id == mainID ? "default.store" : "profile-\(id).store")
    }

    // MARK: - Gestione

    @discardableResult
    func add(name: String, emoji: String, kind: Kind = .collection) -> Profile {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let profile = Profile(id: String(UUID().uuidString.prefix(8).lowercased()), name: trimmed.isEmpty ? "Nuovo profilo" : trimmed,
                              emoji: emoji, kind: kind)
        profiles.append(profile)
        return profile
    }

    func update(_ profile: Profile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = profile
    }

    /// Elimina un profilo e tutti i suoi dati (il principale non si può eliminare).
    func delete(_ profile: Profile) {
        guard profile.id != Self.mainID else { return }
        if currentID == profile.id { currentID = Self.mainID }
        profiles.removeAll { $0.id == profile.id }
        containers[profile.id] = nil
        let url = Self.storeURL(for: profile.id)
        for suffix in ["", "-shm", "-wal"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix))
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: "profiles") }
    }

    // MARK: - Backup

    /// true mentre si importa un backup: `ProfileRoot` toglie le schermate, che altrimenti userebbero dati eliminati.
    private(set) var isRestoring = false
    /// Esito dell'ultima importazione, mostrato da `ProfileRoot`.
    var restoreMessage: String?

    /// Come `container(for:)`, ma fallisce invece di ripiegare su un archivio in memoria che andrebbe perso.
    func persistentContainer(for id: String) throws -> ModelContainer {
        let container = container(for: id)
        guard container.configurations.allSatisfy({ !$0.isStoredInMemoryOnly }) else { throw FullBackup.BackupError.storeUnavailable }
        return container
    }

    /// Mette i profili del backup al posto di quelli attuali (gli archivi sono già stati riempiti).
    func replaceProfiles(_ new: [Profile], current: String) {
        let removed = profiles.filter { old in !new.contains { $0.id == old.id } }
        currentID = new.contains { $0.id == current } ? current : Self.mainID
        for profile in removed { delete(profile) }
        profiles = new
    }

    @MainActor
    func restore(_ backup: FullBackup) {
        guard !isRestoring else { return }
        isRestoring = true
        Task {
            // Il tempo di chiudere Impostazioni e le altre schermate.
            try? await Task.sleep(for: .seconds(0.8))
            do {
                try backup.apply()
                restoreMessage = "Backup importato.\n\(backup.summary)"
            } catch {
                restoreMessage = "Importazione non riuscita: \(error.localizedDescription)"
            }
            containers = [:]
            isRestoring = false
        }
    }

    // MARK: - Spostare tra profili

    /// Sposta una carta in un altro profilo: tutta, oppure una sola copia se `onlyOne` (le altre restano qui).
    func move(_ card: OwnedCard, to target: String, onlyOne: Bool, from context: ModelContext) {
        move(card, to: target, quantity: onlyOne ? 1 : card.quantity, unitCost: card.purchasePrice, from: context)
    }

    /// Sposta `quantity` copie di una carta in un altro profilo, con il loro costo (prezzo pagato a copia).
    /// Le copie spostate spariscono da qui; se le sposti tutte la carta non resta in questo profilo.
    func move(_ card: OwnedCard, to target: String, quantity: Int, unitCost: Double?, from context: ModelContext) {
        let destination = ModelContext(container(for: target))
        let copy = card.duplicate()
        copy.purchasePrice = unitCost
        // Lo storico va letto prima di eliminare l'originale (si cancella insieme a lui).
        let history = (card.history ?? []).map { ($0.date, $0.value) }
        if quantity < card.quantity {
            copy.quantity = quantity
            copy.uuid = UUID()
            card.quantity -= quantity
        } else {
            context.delete(card)
        }
        destination.insert(copy)
        for (date, value) in history {
            let snapshot = CardPriceSnapshot(date: date, value: value)
            destination.insert(snapshot)
            snapshot.card = copy
        }
        try? destination.save()
        try? context.save()
    }

    /// Sposta un sigillato in un altro profilo (tutto o un solo pezzo).
    func move(_ item: SealedItem, to target: String, onlyOne: Bool, from context: ModelContext) {
        move(item, to: target, quantity: onlyOne ? 1 : item.quantity, unitCost: item.purchasePrice, from: context)
    }

    /// Sposta `quantity` pezzi di un sigillato in un altro profilo, con il loro costo.
    func move(_ item: SealedItem, to target: String, quantity: Int, unitCost: Double?, from context: ModelContext) {
        let destination = ModelContext(container(for: target))
        let copy = item.duplicate()
        copy.purchasePrice = unitCost
        // Lo storico va letto prima di eliminare l'originale (si cancella insieme a lui).
        let history = (item.history ?? []).map { ($0.date, $0.value) }
        if quantity < item.quantity {
            copy.quantity = quantity
            copy.uuid = UUID()
            item.quantity -= quantity
        } else {
            context.delete(item)
        }
        destination.insert(copy)
        for (date, value) in history {
            let snapshot = SealedPriceSnapshot(date: date, value: value)
            destination.insert(snapshot)
            snapshot.item = copy
        }
        try? destination.save()
        try? context.save()
    }
}
