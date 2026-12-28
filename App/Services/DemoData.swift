#if DEBUG
import CardPriceKit
import Foundation
import SwiftData

/// Prove del backup nel simulatore: `-testBackupExport` scrive Documents/backup.json, `-testBackupImport` lo importa.
enum BackupTest {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-testBackup") } }

    @MainActor
    static func runIfNeeded() async {
        let args = ProcessInfo.processInfo.arguments
        let file = URL.documentsDirectory.appending(path: "backup.json")
        let log = URL.documentsDirectory.appending(path: "test-backup.txt")
        do {
            if args.contains("-testBackupExport") {
                let backup = try FullBackup.make()
                try backup.encoded().write(to: file)
                try "EXPORT OK\n\(backup.summary)".write(to: log, atomically: true, encoding: .utf8)
            } else if args.contains("-testBackupImport") {
                ProfileStore.shared.restore(try FullBackup.decode(Data(contentsOf: file)))
                while ProfileStore.shared.isRestoring { try await Task.sleep(for: .milliseconds(100)) }
                try "IMPORT \(ProfileStore.shared.restoreMessage ?? "-")".write(to: log, atomically: true, encoding: .utf8)
            }
        } catch { try? "ERRORE \(error)".write(to: log, atomically: true, encoding: .utf8) }
    }
}

/// Solo per lo sviluppo nel simulatore: `-demoData` carica carte di esempio con 60 giorni di storico,
/// `-startTab home|collection|add|sets|settings` apre direttamente una scheda.
enum DemoData {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-demoData") }

    static var startTab: AppTab? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-startTab"), args.indices.contains(i + 1) else { return nil }
        return switch args[i + 1] {
        case "collection": .collection
        case "add": .add
        case "sets": .collection
        case "settings": .collection
        default: .home
        }
    }

    @MainActor
    static func seedIfNeeded(context: ModelContext) {
        guard isEnabled, ((try? context.fetchCount(FetchDescriptor<OwnedCard>())) ?? 0) == 0 else { return }
        let samples: [(id: String, name: String, set: String, setName: String, num: String, total: Int, img: String,
                       variant: CardVariant, lang: String, value: Double, paid: Double?, dex: [Int], wish: Bool)] = [
            ("30th-153", "Sylveon-ex", "30th", "30° Anniversario", "153", 128, "https://assets.tcgdex.net/it/me/30th/153", .holo, "it", 29.54, 20, [700], false),
            ("30th-154", "Gengar-ex", "30th", "30° Anniversario", "154", 128, "https://assets.tcgdex.net/it/me/30th/154", .holo, "it", 58.10, 45, [94], false),
            ("swsh3-20", "Charizard VMAX", "swsh3", "Fiamme Oscure", "20", 189, "https://assets.tcgdex.net/it/swsh/swsh3/20", .holo, "en", 39.05, 30, [6], false),
            ("sv03.5-006", "Charizard-ex", "sv03.5", "151", "006", 165, "https://assets.tcgdex.net/it/sv/sv03.5/006", .holo, "it", 7.67, nil, [6], false),
            ("sv03.5-025", "Pikachu", "sv03.5", "151", "025", 165, "https://assets.tcgdex.net/it/sv/sv03.5/025", .reverse, "it", 1.20, 0.5, [25], false),
            ("swsh7-215", "Umbreon VMAX", "swsh7", "Evoluzioni Eteree", "215", 203, "https://assets.tcgdex.net/en/swsh/swsh7/215", .holo, "en", 1810.0, nil, [197], true),
        ]
        for (index, s) in samples.enumerated() {
            let card = OwnedCard(cardID: s.id, name: s.name, setID: s.set, setName: s.setName, localId: s.num,
                                 setTotal: s.total, rarity: nil, imageBase: s.img)
            card.variant = s.variant
            card.cardLanguage = s.lang
            card.currentValue = s.value
            card.purchasePrice = s.paid
            card.dexIDs = s.dex
            card.isWishlist = s.wish
            card.lastUpdated = .now
            card.quantity = index == 4 ? 3 : 1
            context.insert(card)
            for day in stride(from: 60, through: 0, by: -3) {
                let wave = 1 + 0.12 * sin(Double(day + index * 7) / 6) - Double(day) * 0.002
                let snapshot = CardPriceSnapshot(date: Calendar.current.date(byAdding: .day, value: -day, to: .now)!,
                                                 value: (s.value * wave * 100).rounded() / 100)
                context.insert(snapshot)
                snapshot.card = card
            }
        }
        for day in stride(from: 60, through: 0, by: -2) {
            let total = 136.0 * (1 + 0.1 * sin(Double(day) / 7) - Double(day) * 0.003)
            context.insert(PortfolioSnapshot(date: Calendar.current.date(byAdding: .day, value: -day, to: .now)!,
                                             totalValue: total + 60, totalCost: 97, cardCount: 7,
                                             cardsValue: total, sealedValue: 55 + 7 * cos(Double(day) / 9)))
        }
        let etb = SealedItem(name: "Elite Trainer Box", kind: .etb, setID: "me02", setName: "Fiamme Spettrali", language: "it")
        etb.purchasePrice = 49.9; etb.currentValue = 62; etb.autoPrice = false
        context.insert(etb)
        let box = SealedItem(name: "Box di buste (36)", kind: .boosterBox, setID: "30th", setName: "30° Anniversario", language: "it")
        box.purchasePrice = 160; box.currentValue = 189; box.autoPrice = false
        context.insert(box)
        context.insert(Expense(title: "Box Dominio Delta", amount: 60, date: .now.addingTimeInterval(-86400 * 12), kind: .box))
        context.insert(Expense(title: "Lotto da mercatino", amount: 25, date: .now.addingTimeInterval(-86400 * 40), kind: .lot))
        try? context.save()
    }

    static var opensInvestments: Bool { ProcessInfo.processInfo.arguments.contains("-openInvestments") }

    /// Prova: crea un profilo Scalper con due carte in magazzino e tre vendite, stampa il suo id.
    static func seedScalper(context: ModelContext) {
        let store = ProfileStore.shared
        let profile = store.profiles.first { $0.kind == .scalper } ?? store.add(name: "Vendite", emoji: "💰", kind: .scalper)
        let target = ModelContext(store.container(for: profile.id))
        if ((try? target.fetchCount(FetchDescriptor<Sale>())) ?? 0) == 0 {
            let cards = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
            for card in cards.prefix(3) { target.insert(card.duplicate()) }
            for (i, card) in cards.dropFirst(3).prefix(3).enumerated() {
                let sale = Sale(itemKind: "card", name: card.name)
                sale.setName = card.setName
                sale.imageURL = card.imageURL?.absoluteString
                sale.salePrice = (card.currentValue ?? 10) * 1.2
                sale.fees = 1.5
                sale.purchaseCost = card.purchasePrice ?? (card.currentValue ?? 10) * 0.8
                sale.soldAt = Calendar.current.date(byAdding: .day, value: -i * 9, to: .now)!
                target.insert(sale)
            }
            try? target.save()
        }
        print("SCALPER: \(profile.id)")
    }

    /// Prova: vendita parziale e totale, poi annullamento (la carta deve tornare com'era).
    static func testUndoSale(context: ModelContext) {
        let cards = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
        guard cards.count >= 2 else { return }
        let partial = cards[0], full = cards[1]
        partial.quantity = 2
        let fullID = full.uuid, fullHistory = full.history?.count ?? 0, fullCondition = full.conditionRaw
        func sell(_ card: OwnedCard, qty: Int) -> Sale {
            let sale = Sale(itemKind: "card", name: card.name)
            sale.quantity = qty; sale.salePrice = 10; sale.cardID = card.cardID
            sale.itemUUID = card.uuid; sale.itemData = try? JSONEncoder().encode(CardBackup(card))
            context.insert(sale)
            return sale
        }
        let s1 = sell(partial, qty: 1); partial.quantity -= 1
        let s2 = sell(full, qty: 1); context.delete(full)
        try? context.save()
        let before = (try? context.fetchCount(FetchDescriptor<OwnedCard>())) ?? 0
        s1.undo(in: context); s2.undo(in: context)
        let restored = try? context.fetch(FetchDescriptor<OwnedCard>(predicate: #Predicate { $0.uuid == fullID })).first
        let after = (try? context.fetchCount(FetchDescriptor<OwnedCard>())) ?? 0
        let sales = (try? context.fetchCount(FetchDescriptor<Sale>())) ?? 0
        let line = "UNDO: carte prima \(before) dopo \(after); parziale torna a \(partial.quantity) copie; "
            + "completa ripristinata \(restored != nil) storico \(restored?.history?.count ?? -1)/\(fullHistory) "
            + "condizione uguale \(restored?.conditionRaw == fullCondition); vendite rimaste \(sales)"
        try? line.write(to: URL.documentsDirectory.appending(path: "test-undo.txt"), atomically: true, encoding: .utf8)
    }

    /// Prova: sposta 2 copie su 3 con un costo nuovo, poi una carta intera; scrive il risultato in Documents.
    static func testProfileMove(context: ModelContext) {
        let store = ProfileStore.shared
        let target = store.profiles.first { $0.id != ProfileStore.mainID } ?? store.add(name: "Doppioni", emoji: "🔁")
        let cards = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
        guard cards.count >= 2 else { return }
        let first = cards[0], second = cards[1]
        first.quantity = 3
        let historyCount = first.history?.count ?? 0
        store.move(first, to: target.id, quantity: 2, unitCost: 5, from: context)
        store.move(second, to: target.id, quantity: second.quantity, unitCost: second.purchasePrice, from: context)
        let other = ModelContext(store.container(for: target.id))
        let moved = (try? other.fetch(FetchDescriptor<OwnedCard>())) ?? []
        let remaining = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
        let line = "MOVE: principale \(remaining.count) carte (prima \(cards.count)), rimaste \(first.quantity) copie di \(first.name); "
            + "altro profilo: \(moved.map { "\($0.name)x\($0.quantity) costo \($0.purchasePrice.map { String($0) } ?? "-") storico \($0.history?.count ?? 0)" }) "
            + "(storico originale \(historyCount))"
        try? line.write(to: URL.documentsDirectory.appending(path: "test-move.txt"), atomically: true, encoding: .utf8)
    }
}
#endif
