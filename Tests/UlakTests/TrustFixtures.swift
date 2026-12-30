import Foundation
import Security
import Testing

struct TrustFixtures {
    let bundle: Bundle

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "test.ulak." + UUID().uuidString, "CFBundlePackageType": "BNDL"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: url.appendingPathComponent("Info.plist"))
        for (name, encoded) in Self.certificates {
            let data = try #require(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters))
            try data.write(to: url.appendingPathComponent(name + ".der"))
        }
        try Data("invalid".utf8).write(to: url.appendingPathComponent("malformed.der"))
        bundle = try #require(Bundle(url: url))
    }

    func remove() {
        try? FileManager.default.removeItem(at: bundle.bundleURL)
    }

    // Probe Security directly, independently of the implementation under test.
    static func trustServiceUnavailable() throws -> Bool {
        #if os(macOS)
        let fixtures = try TrustFixtures()
        defer { fixtures.remove() }
        let trust = try fixtures.trust("current")
        var error: CFError?
        guard !SecTrustEvaluateWithError(trust, &error), let error else { return false }
        return CFErrorGetDomain(error) as String == NSOSStatusErrorDomain && CFErrorGetCode(error) == -26276
        #else
        return false
        #endif
    }

    func data(_ name: String) throws -> Data {
        let url = try #require(bundle.url(forResource: name, withExtension: "der"))
        return try Data(contentsOf: url)
    }

    func trust(_ scenario: String) throws -> SecTrust {
        func certificate(_ name: String) throws -> SecCertificate {
            let data = try data(name)
            return try #require(SecCertificateCreateWithData(nil, data as CFData))
        }

        let leaf = try certificate(["next", "wrong-leaf"].contains(scenario) ? scenario : "current")
        let root = try certificate("root")
        var result: SecTrust?
        let status = SecTrustCreateWithCertificates(leaf, SecPolicyCreateBasicX509(), &result)
        try #require(status == errSecSuccess)
        let trust = try #require(result)
        let anchors = scenario == "untrusted" ? [] : [root]
        try #require(SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess)
        try #require(SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess)
        try #require(SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess)
        // 2027-02-01 or 2028-02-01 UTC. Only the leaf expires between these dates.
        let date = Date(timeIntervalSince1970: scenario == "expired" ? 1_832_976_000 : 1_801_440_000)
        try #require(SecTrustSetVerifyDate(trust, date as CFDate) == errSecSuccess)
        return trust
    }

    // Isolated test CA and TLS leaves. "wrong-leaf" is a reissue with "current"'s key.
    private static let certificates = [
        "current": """
        MIIB0TCCAXegAwIBAgIJAKeq1djffJCaMAoGCCqGSM49BAMCMB4xHDAaBgNVBAMME1VsYWsgVW5pdCBU
        ZXN0IFJvb3QwHhcNMjYxMjMwMTMyNDMyWhcNMjcxMjMwMTMyNDMyWjAYMRYwFAYDVQQDDA1hcGkudWxh
        ay50ZXN0MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEpOTBIDTETUOJyMcnnSL92za7mbpiqisPx0NF
        xo0sD4pBdr6ZIDQq20vSn5stJt1zEAD6OO59iw2UpRrxSak89KOBozCBoDAMBgNVHRMBAf8EAjAAMCsG
        A1UdEQQkMCKCDWFwaS51bGFrLnRlc3SCEXN1Yi5hcGkudWxhay50ZXN0MA4GA1UdDwEB/wQEAwIHgDAT
        BgNVHSUEDDAKBggrBgEFBQcDATAdBgNVHQ4EFgQUmBMNWMNeq03QvKUM0nK+5IAnz7MwHwYDVR0jBBgw
        FoAUuUGGaE/w17YGcpkVvH+a8qenJj4wCgYIKoZIzj0EAwIDSAAwRQIhAPsln0HVoPevx5XVUWCBnMph
        Acdooz4vj3TUU2ld6kCIAiA38cPVUqEvO/YumHWcOWFYKgWLrRWXagmscILFVpcZ2A==
        """,
        "next": """
        MIIB0DCCAXegAwIBAgIJAKeq1djffJCbMAoGCCqGSM49BAMCMB4xHDAaBgNVBAMME1VsYWsgVW5pdCBU
        ZXN0IFJvb3QwHhcNMjYxMjMwMTMyNDMzWhcNMjcxMjMwMTMyNDMzWjAYMRYwFAYDVQQDDA1hcGkudWxh
        ay50ZXN0MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEAJ1wqVwln4wsKEIHkpVuVuG/FQ8HJvt1brY/
        M4rqGaiH5cBxaYZ4Ukfz7xfIYsWMn54N3KfopVqsAEZu30bU1KOBozCBoDAMBgNVHRMBAf8EAjAAMCsG
        A1UdEQQkMCKCDWFwaS51bGFrLnRlc3SCEXN1Yi5hcGkudWxhay50ZXN0MA4GA1UdDwEB/wQEAwIHgDAT
        BgNVHSUEDDAKBggrBgEFBQcDATAdBgNVHQ4EFgQUI6DWvrAAPSIH65afCj31/rETJJEwHwYDVR0jBBgw
        FoAUuUGGaE/w17YGcpkVvH+a8qenJj4wCgYIKoZIzj0EAwIDRwAwRAIgQI3UwTyOHwgm6pX8+GcHjH7O
        BWICVwru2LT3xixuOkACIE2NP2B+gKVRR9UFYFi6iw4pX0fHkLroxydZLncFFD43
        """,
        "root": """
        MIIBeDCCAR6gAwIBAgIJAK0TWdK54uHfMAoGCCqGSM49BAMCMB4xHDAaBgNVBAMME1VsYWsgVW5pdCBU
        ZXN0IFJvb3QwHhcNMjYxMjMwMTMyNDMxWhcNMzYxMjI3MTMyNDMxWjAeMRwwGgYDVQQDDBNVbGFrIFVu
        aXQgVGVzdCBSb290MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE+HeIZ5tAguXsIljV9CBqz7zoR2ra
        xXaoHled5/eIMhIoRFqRQdjPJDxNSlP1WiA2ob5ZMfrnPHHKJmFYATWIbKNFMEMwEgYDVR0TAQH/BAgw
        BgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFLlBhmhP8Ne2BnKZFbx/mvKnpyY+MAoGCCqG
        SM49BAMCA0gAMEUCIAWpz9EHOC/6nL3sSn59wyVC/ftnfYVq0dxy3EVORXtRAiEA/EFqceW0YkwCw5uO
        r2vLn94/oSQ2xzSuIAv6gn8dckw=
        """,
        "wrong-leaf": """
        MIIB0TCCAXegAwIBAgIJAKeq1djffJCcMAoGCCqGSM49BAMCMB4xHDAaBgNVBAMME1VsYWsgVW5pdCBU
        ZXN0IFJvb3QwHhcNMjYxMjMwMTMyNDMzWhcNMjcxMjMwMTMyNDMzWjAYMRYwFAYDVQQDDA1hcGkudWxh
        ay50ZXN0MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEpOTBIDTETUOJyMcnnSL92za7mbpiqisPx0NF
        xo0sD4pBdr6ZIDQq20vSn5stJt1zEAD6OO59iw2UpRrxSak89KOBozCBoDAMBgNVHRMBAf8EAjAAMCsG
        A1UdEQQkMCKCDWFwaS51bGFrLnRlc3SCEXN1Yi5hcGkudWxhay50ZXN0MA4GA1UdDwEB/wQEAwIHgDAT
        BgNVHSUEDDAKBggrBgEFBQcDATAdBgNVHQ4EFgQUmBMNWMNeq03QvKUM0nK+5IAnz7MwHwYDVR0jBBgw
        FoAUuUGGaE/w17YGcpkVvH+a8qenJj4wCgYIKoZIzj0EAwIDSAAwRQIgPDfkULBZQln1ZoB3/ks+zxmy
        bC42xc8vsPOEhN1EEpwCIQDFmvC9mMCJYE6mJZ1qyx6Rkk+2VNTUjePCjbpZn+9Kpg==
        """,
    ]
}
