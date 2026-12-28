import Foundation

/// Calcola il valore "medio" di una carta a partire dalle quotazioni delle varie fonti.
///
/// Regole:
/// 1. Ogni fonte ha un peso (default `PriceSourceID.defaultWeight`). Peso 0 = fonte ignorata.
/// 2. Con 3 o più fonti, quelle che si discostano dalla mediana più di `outlierTolerance`
///    (es. 0.6 = ±60%) vengono scartate: un sito con un prezzo assurdo non sballa la media.
/// 3. Il risultato è la media pesata delle fonti rimaste.
public struct PriceAggregator: Sendable {
    public var weights: [PriceSourceID: Double]
    public var outlierTolerance: Double

    public init(weights: [PriceSourceID: Double] = [:], outlierTolerance: Double = 0.6) {
        self.weights = weights
        self.outlierTolerance = outlierTolerance
    }

    public func weight(for source: PriceSourceID) -> Double {
        max(0, weights[source] ?? source.defaultWeight)
    }

    public func aggregate(_ quotes: [PriceQuote], currency: String, date: Date = Date(),
                          failures: [String: String] = [:]) -> PriceEstimate? {
        let usable = quotes.filter { $0.amount > 0 && weight(for: $0.source) > 0 }
        guard !usable.isEmpty else { return nil }

        var kept = usable
        var discarded: [PriceQuote] = []
        if usable.count >= 3 {
            let median = Self.median(usable.map(\.amount))
            kept = usable.filter { abs($0.amount - median) / median <= outlierTolerance }
            discarded = usable.filter { abs($0.amount - median) / median > outlierTolerance }
            if kept.isEmpty { kept = usable; discarded = [] }
        }

        let totalWeight = kept.reduce(0) { $0 + weight(for: $1.source) }
        let value = kept.reduce(0) { $0 + $1.amount * weight(for: $1.source) } / totalWeight
        return PriceEstimate(value: (value * 100).rounded() / 100, currency: currency,
                             quotes: kept, discarded: discarded, date: date, failures: failures)
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
