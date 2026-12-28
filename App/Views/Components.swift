import CardPriceKit
import SwiftUI
import UIKit

enum Theme {
    /// Rosso Pokémon classico.
    static let accent = Color(red: 0.87, green: 0.13, blue: 0.13)
    static let accentSoft = Color(red: 0.87, green: 0.13, blue: 0.13).opacity(0.13)
    /// Rosso scuro, per le sfumature.
    static let accentDeep = Color(red: 0.62, green: 0.05, blue: 0.12)
    static let gain = Color(red: 0.13, green: 0.72, blue: 0.45)
    static let loss = Color(red: 0.94, green: 0.32, blue: 0.36)
    /// Rosso acceso → rosso Pokémon → cremisi scuro.
    static let heroGradient = LinearGradient(
        colors: [Color(red: 0.96, green: 0.32, blue: 0.20), Color(red: 0.87, green: 0.13, blue: 0.13),
                 Color(red: 0.62, green: 0.05, blue: 0.12)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
    static let surface = Color(.secondarySystemGroupedBackground)

    static func sourceColor(_ source: PriceSourceID) -> Color {
        switch source {
        case .cardmarket: Color(red: 0.11, green: 0.42, blue: 0.85)
        case .cardtrader: Color(red: 0.95, green: 0.55, blue: 0.10)
        case .ebaySold: Color(red: 0.89, green: 0.20, blue: 0.35)
        case .ebayListings: Color(red: 0.89, green: 0.20, blue: 0.35).opacity(0.6)
        }
    }
}

extension Double {
    func money(_ currency: String) -> String {
        formatted(.currency(code: currency).locale(Locale(identifier: "it_IT")))
    }

    var percent: String {
        formatted(.percent.precision(.fractionLength(1)).sign(strategy: .always()))
    }
}

/// Immagine della carta con proporzioni corrette e segnaposto.
/// Le immagini orizzontali (es. le metà delle carte LEGEND) vengono ruotate in verticale come sugli altri siti.
struct CardImage: View {
    var url: URL?
    var cornerRadius: CGFloat = 6

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().transition(.opacity)
            } else {
                placeholder.overlay {
                    if failed || url == nil { Image(systemName: "photo").foregroundStyle(.secondary) } else { ProgressView() }
                }
            }
        }
        .aspectRatio(63.0 / 88.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: url) { await load() }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.quaternary)
    }

    private func load() async {
        guard let url else { image = nil; return }
        if let cached = CardImageCache.shared.object(forKey: url as NSURL) { image = cached; return }
        image = nil
        failed = false
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let loaded = UIImage(data: data) else { failed = true; return }
            let upright = loaded.size.width > loaded.size.height * 1.05 ? loaded.rotatedToPortrait() : loaded
            CardImageCache.shared.setObject(upright, forKey: url as NSURL)
            withAnimation(.easeOut(duration: 0.2)) { image = upright }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

/// Immagini già scaricate (e già ruotate) in memoria, per non rifare il lavoro scorrendo le griglie.
enum CardImageCache {
    static let shared: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 400
        return cache
    }()
}

extension UIImage {
    /// Ruota di 90° in senso antiorario (nome della carta sul lato sinistro, come nelle scansioni ufficiali).
    func rotatedToPortrait() -> UIImage {
        let newSize = CGSize(width: size.height, height: size.width)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: newSize, format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: newSize.width / 2, y: newSize.height / 2)
            cg.rotate(by: -.pi / 2)
            draw(in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        }
    }
}

/// Badge verde/rosso con la variazione percentuale.
struct ChangeBadge: View {
    var change: Double?
    var compact = false

    var body: some View {
        if let change, change.isFinite {
            let up = change >= 0
            HStack(spacing: 2) {
                Image(systemName: up ? "arrow.up.right" : "arrow.down.right")
                Text(abs(change).formatted(.percent.precision(.fractionLength(1))))
            }
            .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
            .foregroundStyle(up ? Theme.gain : Theme.loss)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((up ? Theme.gain : Theme.loss).opacity(0.12), in: Capsule())
        }
    }
}

struct Chip: View {
    var text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
    }
}

/// Riga di una carta nella lista della collezione.
struct CardRow: View {
    var card: OwnedCard
    var changeDays = 7
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 12) {
            CardImage(url: card.thumbnailURL, cornerRadius: 4)
                .frame(width: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.name).font(.headline).lineLimit(1)
                Text("\(card.setName) · \(card.numberText)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 4) {
                    if let grading = card.grading {
                        Chip(text: grading.displayName, color: .orange)
                    } else if card.variant != .normal {
                        Chip(text: card.variant.displayName, color: Theme.accent)
                    }
                    Chip(text: "\(AppSettings.languageFlag(card.cardLanguage)) \(card.cardLanguage.uppercased())")
                    if card.estimate?.languageFallback == true {
                        Image(systemName: "exclamationmark.circle.fill").font(.caption2).foregroundStyle(.orange)
                    }
                    if card.quantity > 1 { Chip(text: "×\(card.quantity)") }
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                if let value = card.currentValue {
                    Text(settings.money(card.totalValue, card.currency)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    if card.quantity > 1 {
                        Text("\(settings.money(value, card.currency)) cad.").font(.caption2).foregroundStyle(.secondary)
                    }
                    ChangeBadge(change: card.change(overDays: changeDays), compact: true)
                } else if card.lastError != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Tile con titolo piccolo e valore grande.
struct StatTile: View {
    var title: String
    var value: String
    var tint: Color = .primary
    /// Stile traslucido per i riquadri sopra il gradiente viola.
    var onGradient = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption)
                .foregroundStyle(onGradient ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(.secondary))
            Text(value).font(.subheadline.weight(.bold))
                .foregroundStyle(onGradient && tint == .primary ? .white : tint)
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            if onGradient {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.white.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface)
            }
        }
    }
}

/// Sfondo delle card principali: gradiente + due cerchi sfumati per dare profondità.
struct HeroBackground: View {
    var cornerRadius: CGFloat = 26

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Theme.heroGradient)
            .overlay(alignment: .topTrailing) {
                Circle().fill(.white.opacity(0.13)).frame(width: 190).blur(radius: 2).offset(x: 70, y: -80)
            }
            .overlay(alignment: .bottomLeading) {
                Circle().fill(Color(red: 1, green: 0.78, blue: 0.30).opacity(0.22)).frame(width: 160).blur(radius: 30).offset(x: -40, y: 60)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(color: Theme.accent.opacity(0.35), radius: 18, y: 10)
            // Solo decorazione: le bolle che escono dal riquadro non devono "rubare" i tocchi ai pulsanti vicini.
            .allowsHitTesting(false)
    }
}

/// Selettore a pillola (al posto del segmented di sistema, che su iOS 26 nella barra
/// prende una seconda cornice "vetro").
struct PillPicker<Value: Hashable>: View {
    @Binding var selection: Value
    var options: [(value: Value, label: String)]
    /// Variante bianca per l'uso sopra il gradiente.
    var onGradient = false
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.25)) { selection = option.value }
                } label: {
                    Text(option.label)
                        .font(.subheadline.weight(selected ? .bold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? (onGradient ? Theme.accent : .white)
                                                  : (onGradient ? .white.opacity(0.85) : .secondary))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(onGradient ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.heroGradient))
                                    .matchedGeometryEffect(id: "pill", in: namespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Capsule().fill(onGradient ? AnyShapeStyle(.white.opacity(0.14)) : AnyShapeStyle(Theme.surface)))
    }
}

/// Riga "per set" della collezione: logo, numero carte, lingue presenti, valore.
struct SetGroupRow: View {
    var setID: String
    var name: String
    var cards: [OwnedCard]
    var logo: URL?
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 12) {
            SetLogo(url: logo, setID: setID).frame(width: 64, height: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline).lineLimit(1)
                HStack(spacing: 6) {
                    let count = cards.reduce(0) { $0 + $1.quantity }
                    Text("\(count) cart\(count == 1 ? "a" : "e")").font(.caption).foregroundStyle(.secondary)
                    Text(Set(cards.map(\.cardLanguage)).sorted().map(AppSettings.languageFlag).joined(separator: " "))
                        .font(.caption)
                }
            }
            Spacer()
            Text(settings.money(cards.reduce(0) { $0 + $1.totalValue }))
                .font(.subheadline.weight(.semibold)).monospacedDigit()
        }
        .padding(.vertical, 2)
    }
}

extension Locale {
    /// L'app è solo in italiano: date e importi sempre in italiano, qualunque sia la lingua del telefono.
    static let app = Locale(identifier: "it_IT")
}


/// Pulsante "Ordina" dentro un set: Numero ↑ / ↓, Prezzo ↑ / ↓. `numberTitle` per i sigillati è "Nome".
struct OrderMenu: View {
    @Binding var order: CollectionOrder
    var numberTitle = "Numero"

    var body: some View {
        Menu {
            Picker("Ordina", selection: $order) {
                ForEach(CollectionOrder.allCases) { option in
                    Label(option.isNumber ? numberTitle : option.title, systemImage: option.icon).tag(option)
                }
            }
        } label: {
            // Compatto, per stare accanto a Tutte / Possedute / Mancanti: "#" = numero (o nome), "€" = prezzo.
            HStack(spacing: 2) {
                Text(order.isNumber ? (numberTitle == "Numero" ? "#" : "A–Z") : "€")
                    .font(.subheadline.weight(.bold))
                Image(systemName: order.icon).font(.caption.weight(.heavy))
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 12)
            .frame(minWidth: 52, minHeight: 44)
            .background(Theme.surface, in: Capsule())
        }
        .accessibilityLabel("Ordina per \(order.isNumber ? numberTitle : order.title), \(order.ascending ? "crescente" : "decrescente")")
    }
}
