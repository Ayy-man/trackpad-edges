import Testing
@testable import EdgeCore

@Test func settingsDefaults() {
    let s = Settings()
    #expect(s.rightEdge == .volume)
    #expect(s.leftEdge == .brightness)
    #expect(s.clamped() == s)
}
