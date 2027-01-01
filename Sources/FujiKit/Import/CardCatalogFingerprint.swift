import Foundation

public enum CardCatalogMatch: Sendable, Equatable {
    case unchanged
    /// Number of new handles to request with ListHint(last:).
    case appended(newCount: Int)
    case changed
}

/// A cache hint for a complete, newest-first card listing. Three samples cannot detect every
/// edit between them. Never use this as proof of identity for resuming a partial transfer.
public struct CardCatalogFingerprint: Sendable, Equatable, Codable {
    public struct Sample: Sendable, Equatable, Codable {
        /// The source's handle, e.g. "ptp:381".
        public let id: String
        public let name: String
        /// Camera wall time including its UTC offset when available.
        public let captured: String?

        fileprivate init(_ item: ImportItem) {
            id = item.id
            name = item.name
            captured = item.captured?.iso
        }
    }

    public let totalCount: Int
    public let newest: Sample
    public let middle: Sample
    public let oldest: Sample

    /// Pass the whole catalog in the order returned by PTPCardSource.list. On a card
    /// with fewer than three photos, coincident anchors need only one probe.
    public static func capture(from items: [ImportItem]) -> Self? {
        guard let first = items.first, let last = items.last else { return nil }
        return Self(totalCount: items.count, newest: Sample(first),
                    middle: Sample(items[items.count / 2]), oldest: Sample(last))
    }

    /// Zero-based indices in the new, newest-first handle list. Check the *old* newest and
    /// midpoint, shifted by the number of additions. A shorter catalog always invalidates.
    public func sampleIndices(totalCount freshCount: Int) -> [Int] {
        guard totalCount > 0, freshCount >= totalCount else { return [] }
        let delta = freshCount - totalCount
        if totalCount == 1 { return [delta] }
        if totalCount == 2 { return [delta, delta + 1] }
        return [delta, delta + totalCount / 2, freshCount - 1]
    }

    /// Supply only the newly described items at sampleIndices(totalCount:), in that order.
    public func match(totalCount freshCount: Int, samples: [ImportItem]) -> CardCatalogMatch {
        let indices = sampleIndices(totalCount: freshCount)
        guard !indices.isEmpty, samples.count == indices.count,
              Sample(samples[0]) == newest, Sample(samples[samples.count / 2]) == middle,
              Sample(samples[samples.count - 1]) == oldest else { return .changed }
        return freshCount == totalCount ? .unchanged : .appended(newCount: freshCount - totalCount)
    }

    /// Convenience for an already available, newest-first catalog.
    public func match(items: [ImportItem]) -> CardCatalogMatch {
        match(totalCount: items.count, samples: sampleIndices(totalCount: items.count).map { items[$0] })
    }
}
