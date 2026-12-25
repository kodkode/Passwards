import Foundation

extension WatchtowerReport {
    /// The report for some of the items only, e.g. those of a collection, with the
    /// score worked out for just them. Groups of equal passwords and copies stay
    /// whole: an item is still reused when the other one is somewhere else.
    public func limited(to itemIDs: Set<String>) -> WatchtowerReport {
        var report = self
        report.flagged = flagged.compactMapValues {
            let kept = $0.intersection(itemIDs)
            return kept.isEmpty ? nil : kept
        }
        report.strengths = strengths.mapValues { $0.intersection(itemIDs) }
        report.siteBreaches = siteBreaches.filter { itemIDs.contains($0.key) }
        report.expiryDates = expiryDates.filter { itemIDs.contains($0.key) }
        report.score = report.computedScore()
        return report
    }
}
