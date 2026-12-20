import Testing
@testable import StalkerKit

@Suite
struct StalkerIdentityTests {
    @Test
    func macNormalizationAndValidation() {
        #expect(StalkerIdentity.normalizeMAC("00-1a-79-ab-cd-ef") == "00:1A:79:AB:CD:EF")
        #expect(StalkerIdentity.normalizeMAC("001a79abcdef") == "00:1A:79:AB:CD:EF")
        #expect(StalkerIdentity.normalizeMAC("  00:1a:79:01:02:03  ") == "00:1A:79:01:02:03")

        #expect(StalkerIdentity.isValidMAC("00:1A:79:01:02:03"))
        #expect(StalkerIdentity.isValidMAC("001a79010203"))
        #expect(!StalkerIdentity.isValidMAC("00:1A:79:ZZ:02:03"))
        #expect(!StalkerIdentity.isValidMAC("00:1A:79"))

        #expect(StalkerIdentity.isInfomirOUI("00-1a-79-11-22-33"))
        #expect(!StalkerIdentity.isInfomirOUI("AA:BB:CC:11:22:33"))
    }

    @Test
    func randomMAGMACFormat() {
        let mac = StalkerIdentity.generateRandomMAGMAC()
        #expect(StalkerIdentity.isValidMAC(mac))
        #expect(StalkerIdentity.isInfomirOUI(mac))
    }

    @Test
    func prehashAndStbEmuDerivationDeterministic() {
        let mac = "00:1A:79:12:34:56"
        let prehash1 = StalkerIdentity.prehash(forMAC: mac)
        let prehash2 = StalkerIdentity.prehash(forMAC: "00-1a-79-12-34-56")
        #expect(prehash1 == prehash2)
        #expect(prehash1.count == 40)

        let id1 = StalkerIdentity.deriveStbEmuIdentity(forMAC: mac)
        let id2 = StalkerIdentity.deriveStbEmuIdentity(forMAC: "001a79123456")
        #expect(id1 == id2)
        #expect(id1.serialNumber.count == 13)
        #expect(id1.deviceID.count == 64)
        #expect(id1.deviceID == id1.deviceID2)
        #expect(id1.signature.count == 64)
    }

    @Test
    func headersAndCookieFormat() {
        let portal = StalkerPortal(
            name: "Test",
            portalURL: "http://tv.example.com:8080/c/",
            macAddress: "00-1a-79-aa-bb-cc",
            serialNumber: "ABC1234567890",
            timezone: "America/New_York"
        )
        let headers = StalkerIdentity.buildRequestHeaders(portal: portal, token: "TOK99", includeSerialHeader: true)
        #expect(headers["Authorization"] == "Bearer TOK99")
        #expect(headers["SN"] == "ABC1234567890")
        #expect(headers["X-User-Agent"] == "Model: MAG250; Link: WiFi")
        #expect(headers["Referer"] == "http://tv.example.com:8080/c/")
        #expect(headers["Cookie"]?.contains("mac=00%3A1A%3A79%3AAA%3ABB%3ACC") == true)
        #expect(headers["Cookie"]?.contains("timezone=America%2FNew_York") == true)
    }
}
