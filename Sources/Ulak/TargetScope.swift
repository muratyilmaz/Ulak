import Foundation
import UlakCore

struct TargetScope: Sendable {
    let host: String
    private let port: Int
    private let prefix: [String]

    init(baseURL: URL, service: Service?) throws(UlakError) {
        guard let host = baseURL.host?.lowercased(), !host.isEmpty,
              baseURL.scheme?.lowercased() == "https",
              baseURL.user == nil, baseURL.password == nil,
              (1...65535).contains(baseURL.port ?? 443) else {
            throw UlakError(.security)
        }
        self.host = host
        port = baseURL.port ?? 443
        var root = baseURL
        let path = service?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        if !path.isEmpty { root.appendPathComponent(path) }
        prefix = try Self.segments(of: root)
    }

    func validate(_ request: URLRequest) throws(UlakError) {
        guard let url = request.url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == host,
              (url.port ?? 443) == port,
              url.user == nil, url.password == nil,
              request.value(forHTTPHeaderField: "Host") == nil,
              try Self.segments(of: url).starts(with: prefix) else {
            throw UlakError(.security)
        }
    }

    private static func segments(of url: URL) throws(UlakError) -> [String] {
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath,
              !path.contains("//") else {
            throw UlakError(.security)
        }
        var result: [String] = []
        for raw in path.split(separator: "/") {
            // Reject ambiguous separators, traversal and further layers of escaping.
            guard let segment = String(raw).removingPercentEncoding,
                  segment != ".", segment != "..",
                  !segment.contains("/"), !segment.contains("\\"),
                  !segment.contains("%"), !segment.contains("\0") else {
                throw UlakError(.security)
            }
            result.append(segment)
        }
        return result
    }
}
