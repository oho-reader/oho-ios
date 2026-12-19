import Testing

@testable import OhoCore

@Suite("OhoCore Environment Smoke Tests")
struct OhoCoreTests {
    @Test("Core module loads and exposes version")
    func coreVersionIsNonEmpty() {
        #expect(!OhoCoreVersion.value.isEmpty)
        #expect(OhoCoreVersion.value == "0.1.0")
    }
}
