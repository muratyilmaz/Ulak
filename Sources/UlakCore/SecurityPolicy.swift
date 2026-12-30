import Foundation
import Security

/// A set of exact leaf certificate matches for one host, checked after system TLS trust succeeds.
public struct CertificatePins: Sendable {
    package let host: String
    package let leaves: Set<Data>

    /// Loads one or more DER-encoded certificates from a bundle.
    ///
    /// - Parameters:
    ///   - host: An exact host name without scheme, port, path, or wildcard.
    ///   - names: Resource names ending in `.der` or `.cer`. A bare name implies `.der`.
    ///   - bundle: The bundle containing both active and upcoming certificates.
    /// - Throws: A security error for an invalid host, empty list, or unreadable or malformed certificate.
    public init(host: String, names: [String], bundle: Bundle) throws(UlakError) {
        guard !names.isEmpty, !host.isEmpty,
              host.utf8.allSatisfy({ (33...126).contains($0) }),
              !host.contains("*"), !host.contains("%"),
              URL(string: "https://" + host)?.host?.lowercased() == host.lowercased()
        else { throw UlakError(.security) }

        var leaves = Set<Data>()
        for name in names {
            let ext = ["der", "cer"].contains((name as NSString).pathExtension.lowercased()) ? nil : "der"
            guard !name.isEmpty, let url = bundle.url(forResource: name, withExtension: ext) else {
                throw UlakError(.security)
            }

            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw UlakError(.security, underlyingError: error)
            }
            guard let certificate = SecCertificateCreateWithData(nil, data as CFData),
                  SecCertificateCopyData(certificate) as Data == data else {
                throw UlakError(.security)
            }
            leaves.insert(data)
        }
        self.host = host.lowercased()
        self.leaves = leaves
    }
}
