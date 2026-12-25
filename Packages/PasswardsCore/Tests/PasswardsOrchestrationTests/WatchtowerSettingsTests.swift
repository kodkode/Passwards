import PasswardsCore
import PasswardsOrchestration
import Testing

/// The privacy switch people may already have turned off must keep working.
@Test func breachLookupSwitchKeepsItsKey() {
    #expect(WatchtowerCheck.vulnerablePasswords.settingsKey == SettingsKeys.watchtowerHIBPEnabled)
    #expect(Set(WatchtowerCheck.allCases.map(\.settingsKey)).count == WatchtowerCheck.allCases.count)
}
