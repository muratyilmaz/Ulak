import Darwin
import Foundation
import os

// Only this test origin uses HTTP. Production target validation remains HTTPS-only.
final class CacheFixture {
    private let source: any DispatchSourceRead
    private let release = DispatchSemaphore(value: 0)
    private let log = OSAllocatedUnfairLock(initialState: [(path: String, validator: String?)]())
    let baseURL: URL

    static func loopbackRestricted() throws -> Bool {
        #if os(macOS)
        do { Darwin.close(try bindLoopback()) }
        catch POSIXError.EPERM { return true }
        #endif
        return false
    }

    private static func bindLoopback() throws -> Int32 {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard status == 0 else {
            let error = POSIXError(.init(rawValue: errno) ?? .EIO)
            Darwin.close(socket)
            throw error
        }
        return socket
    }

    private static func write(_ response: String, to socket: Int32) {
        response.withCString { bytes in
            var offset = 0
            while offset < response.utf8.count {
                let sent = send(socket, bytes + offset, response.utf8.count - offset, 0)
                if sent < 0 && errno == EINTR { continue }
                guard sent > 0 else { return }
                offset += sent
            }
        }
    }

    init() throws {
        let socket = try Self.bindLoopback()
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &size) }
        }
        guard status == 0, fcntl(socket, F_SETFL, O_NONBLOCK) == 0, listen(socket, 8) == 0 else {
            let error = POSIXError(.init(rawValue: errno) ?? .EIO)
            Darwin.close(socket)
            throw error
        }
        baseURL = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/")!
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: DispatchQueue(label: "cache.fixture"))
        source.setCancelHandler { Darwin.close(socket) }
        source.setEventHandler { [log, release] in
            let connection = accept(socket, nil, nil)
            guard connection >= 0 else { return }
            defer { Darwin.close(connection) }
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            var enabled: Int32 = 1
            guard fcntl(connection, F_SETFL, 0) == 0,
                  setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &enabled, 4) == 0,
                  setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
                  setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
            else { return }
            var message = ""
            var bytes = [UInt8](repeating: 0, count: 4096)
            while !message.contains("\r\n\r\n") {
                let count = recv(connection, &bytes, 4096, 0)
                guard count > 0, message.utf8.count < 16384 else { return }
                message += String(decoding: bytes.prefix(count), as: UTF8.self)
            }
            let lines = message.components(separatedBy: "\r\n")
            guard let target = lines[0].split(separator: " ").dropFirst().first else { return }
            let path = String(target.dropFirst())
            let validator = lines.first { $0.lowercased().hasPrefix("if-none-match:") }?
                .dropFirst("if-none-match:".count).trimmingCharacters(in: .whitespaces)
            if path == "upload", message.hasSuffix("\r\n\r\n") {
                // Confirm body bytes arrived, then let backpressure stop the sender.
                if lines.contains(where: { $0.lowercased().hasPrefix("expect: 100-continue") }) {
                    Self.write("HTTP/1.1 100 Continue\r\n\r\n", to: connection)
                }
                guard recv(connection, &bytes, 4096, 0) > 0 else { return }
            }
            let hit = log.withLock {
                $0.append((path, validator))
                return $0.count
            }
            if path == "redirect" {
                Self.write("HTTP/1.1 302 Found\r\nLocation: /denied\r\nContent-Length: 0\r\n\r\n", to: connection)
                return
            }
            if path == "download" || path == "upload" {
                if path == "download" {
                    Self.write("HTTP/1.1 200 OK\r\nContent-Length: 4194304\r\n\r\n" +
                               String(repeating: "a", count: 131072), to: connection)
                }
                // Keep the transfer in flight until the client cancels or the test times out.
                _ = release.wait(timeout: .now() + 6)
                return
            }
            let unchanged = path == "revalidate" && validator == "\"v1\""
            let status = unchanged ? "304 Not Modified" : "200 OK"
            let body = unchanged ? "" : "response-\(hit)"
            let policy = switch path {
            case "no-store": "max-age=600, no-store"
            case "cookie": "max-age=600\r\nSet-Cookie: id=private"
            case "private": "private, max-age=600"
            case "revalidate": "no-cache\r\nETag: \"v1\""
            default: "public, max-age=600"
            }
            let response = "HTTP/1.1 \(status)\r\nConnection: close\r\nCache-Control: \(policy)\r\n"
                + "Content-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
            Self.write(response, to: connection)
        }
        source.resume()
    }

    func hits(_ path: String) -> Int { log.withLock { $0.filter { $0.path == path }.count } }
    var validator: String? { log.withLock { $0.last?.validator } }

    deinit {
        release.signal()
        source.cancel()
    }
}
