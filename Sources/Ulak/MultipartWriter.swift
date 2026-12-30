import Foundation
import UlakCore

struct MultipartBody: Sendable {
    let url: URL
    let contentType: String
    let size: Int64?

    init?(_ body: RequestBody?, directory: URL) throws(UlakError) {
        guard case .multipart(let parts) = body else { return nil }
        url = directory.appendingPathComponent(UUID().uuidString)
        do {
            let boundary = try MultipartWriter.write(parts, to: url)
            contentType = "multipart/form-data; boundary=\(boundary)"
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            size = values?.fileSize.map { Int64($0) }
        } catch {
            throw UlakError(error is CancellationError ? .cancelled : .encoding, underlyingError: error)
        }
    }
}

enum MultipartWriter {
    private enum WritingError: Error { case invalidHeader, invalidSource }

    static func write(_ parts: [Part], to url: URL) throws -> String {
        let boundary = UUID().uuidString
        try Data().write(to: url, options: .withoutOverwriting)
        do {
            let output = try FileHandle(forWritingTo: url)
            for part in parts {
                try Task.checkCancellation()
                try output.write(contentsOf: Data("--\(boundary)\r\n".utf8))
                switch part {
                case let .text(name, value):
                    try output.write(contentsOf: header(name))
                    try output.write(contentsOf: Data(value.utf8))
                case let .data(name, data, filename, contentType):
                    try output.write(contentsOf: header(name, filename, contentType))
                    try output.write(contentsOf: data)
                case let .file(name, source, filename, contentType):
                    guard source.isFileURL, try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                    else { throw WritingError.invalidSource }
                    try output.write(contentsOf: header(name, filename ?? source.lastPathComponent, contentType))
                    let input = try FileHandle(forReadingFrom: source)
                    defer { try? input.close() }
                    while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
                        try Task.checkCancellation()
                        try output.write(contentsOf: chunk)
                    }
                }
                try output.write(contentsOf: Data("\r\n".utf8))
            }
            try output.write(contentsOf: Data("--\(boundary)--\r\n".utf8))
            try output.close()
            return boundary
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func header(_ name: String, _ filename: String? = nil, _ type: String? = nil) throws -> Data {
        for field in [name, filename, type].compactMap({ $0 }) {
            guard field.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                throw WritingError.invalidHeader
            }
        }
        func escaped(_ field: String) -> String {
            field.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        var line = "Content-Disposition: form-data; name=\"\(escaped(name))\""
        if let filename { line += "; filename=\"\(escaped(filename))\"" }
        if let type { line += "\r\nContent-Type: \(type)" }
        return Data((line + "\r\n\r\n").utf8)
    }
}
