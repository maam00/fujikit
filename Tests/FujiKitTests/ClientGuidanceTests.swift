import Testing
import FujiKit

@Test("Host apps can display network and pairing errors without sending users to a different app")
func clientNeutralGuidance() {
    let network = ImportError.localNetworkDenied.description
    #expect(network.contains("Local Network"))
    for text in [network, FujiBLEError.pairingKeyMissing.description, FujiBLEError.unauthorized.description] {
        #expect(!text.contains("Dial In"))
    }
}
