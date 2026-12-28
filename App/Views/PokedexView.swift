import CardPriceKit
import SwiftData
import SwiftUI

/// Progetto Pokédex: una carta per ogni specie. Le specie mancanti sono in ombra.
struct PokedexView: View {
    @Environment(CatalogStore.self) private var catalog
    @Query(filter: #Predicate<OwnedCard> { !$0.isWishlist }) private var owned: [OwnedCard]

    @State private var generation = 0      // 0 = tutte
    @State private var onlyMissing = false
    @State private var selected: CatalogStore.Species?

    private var cardsByDex: [Int: [OwnedCard]] {
        var result: [Int: [OwnedCard]] = [:]
        for card in owned { for dex in card.dexIDs ?? [] { result[dex, default: []].append(card) } }
        return result
    }

    private var visible: [CatalogStore.Species] {
        let byDex = cardsByDex
        var list = catalog.species
        if generation > 0 {
            let range = CatalogStore.generations[generation - 1].range
            list = list.filter { range.contains($0.id) }
        }
        if onlyMissing { list = list.filter { byDex[$0.id] == nil } }
        return list
    }

    var body: some View {
        let byDex = cardsByDex
        ScrollView {
            VStack(spacing: 16) {
                summary(ownedCount: byDex.keys.filter { $0 <= 1025 }.count)
                HStack {
                    Menu {
                        Picker("Generazione", selection: $generation) {
                            Text("Tutte le generazioni").tag(0)
                            ForEach(Array(CatalogStore.generations.enumerated()), id: \.offset) { index, gen in
                                Text("Gen \(gen.name)").tag(index + 1)
                            }
                        }
                    } label: {
                        Label(generation == 0 ? "Tutte" : "Gen \(CatalogStore.generations[generation - 1].name)",
                              systemImage: "line.3.horizontal.decrease.circle")
                    }
                    Spacer()
                    Toggle("Solo mancanti", isOn: $onlyMissing).fixedSize()
                }
                .font(.subheadline)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 10)], spacing: 10) {
                    ForEach(visible) { species in
                        let has = byDex[species.id] != nil
                        Button { selected = species } label: {
                            VStack(spacing: 2) {
                                AsyncImage(url: species.spriteURL) { image in
                                    image.resizable().interpolation(.none).scaledToFit()
                                } placeholder: { Color.clear }
                                .frame(width: 60, height: 60)
                                .saturation(has ? 1 : 0)
                                .brightness(has ? 0 : -0.6)
                                .opacity(has ? 1 : 0.35)
                                Text("#\(String(format: "%04d", species.id))")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(has ? Theme.accent : .secondary)
                                Text(species.displayName).font(.system(size: 10, weight: .medium)).lineLimit(1)
                                    .foregroundStyle(has ? .primary : .secondary)
                            }
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity)
                            .background(has ? Theme.accent.opacity(0.1) : Color(.secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Progetto Pokédex")
        .navigationBarTitleDisplayMode(.inline)
        .task { await catalog.loadSpecies() }
        .sheet(item: $selected) { species in
            NavigationStack { SpeciesView(species: species, cards: byDex[species.id] ?? []) }
                .presentationDetents([.medium, .large])
        }
        .overlay {
            if catalog.species.isEmpty { ProgressView() }
        }
    }

    private func summary(ownedCount: Int) -> some View {
        let progress = Double(ownedCount) / 1025
        return HStack(spacing: 16) {
            ProgressRing(progress: progress, lineWidth: 9).frame(width: 74, height: 74)
                .overlay(Text(progress.formatted(.percent.precision(.fractionLength(0)))).font(.subheadline.weight(.bold)))
            VStack(alignment: .leading, spacing: 4) {
                Text("\(ownedCount) / 1025").font(.title2.bold()).monospacedDigit()
                Text("specie con almeno una carta nella collezione").font(.caption).foregroundStyle(.secondary)
                if generation > 0 {
                    let range = CatalogStore.generations[generation - 1].range
                    let genOwned = cardsByDex.keys.filter { range.contains($0) }.count
                    Text("Gen \(CatalogStore.generations[generation - 1].name): \(genOwned)/\(range.count)")
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                }
            }
            Spacer()
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Dettaglio specie: le tue carte di quel Pokémon oppure la ricerca per aggiungerne una.
struct SpeciesView: View {
    let species: CatalogStore.Species
    let cards: [OwnedCard]
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var results: [CardSummary] = []
    @State private var isLoading = false
    @State private var selected: CardSummary?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !cards.isEmpty {
                    Text("Nella tua collezione").font(.headline)
                    ForEach(cards) { card in CardRow(card: card) }
                    Divider()
                }
                Text(cards.isEmpty ? "Scegli una carta da aggiungere" : "Altre carte di \(species.displayName)")
                    .font(.headline)
                if isLoading { ProgressView().frame(maxWidth: .infinity) }
                CardGrid(cards: results, ownedIDs: Set(cards.map(\.cardID))) { selected = $0 }
            }
            .padding()
        }
        .navigationTitle("#\(species.id) \(species.displayName)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() } } }
        .task {
            isLoading = true
            // PokeAPI usa i nomi inglesi ("mr-mime"): li cerchiamo così su TCGdex.
            let query = species.name.replacingOccurrences(of: "-", with: " ")
            results = (try? await TCGdexClient().search(name: query, language: settings.catalogLanguage, limit: 120)) ?? []
            isLoading = false
        }
        .sheet(item: $selected) { card in
            NavigationStack { AddCardView(cardID: card.id) }
        }
    }
}
