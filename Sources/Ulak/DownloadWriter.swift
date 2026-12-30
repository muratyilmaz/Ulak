import Darwin
import Foundation
import UlakCore

struct DownloadWriter: Sendable {
    private let destination: URL
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("download") }

    init(destination: URL) throws(UlakError) {
        guard destination.isFileURL, !destination.hasDirectoryPath,
              !destination.path.contains("\0"),
              !FileManager.default.fileExists(atPath: destination.path) else {
            throw UlakError(.file)
        }
        self.destination = destination
        // Stage on the destination volume so the exclusive rename is atomic.
        directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".ulak-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw UlakError(.file, underlyingError: error)
        }
    }

    func stage(_ temporary: URL) throws(UlakError) {
        do {
            try FileManager.default.moveItem(at: temporary, to: file)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw UlakError(.file, underlyingError: error)
        }
    }

    func discardAttempt() throws(UlakError) {
        // A transport failure may occur before Foundation hands us a file.
        guard unlink(file.path) == 0 || errno == ENOENT else {
            throw UlakError(.file, underlyingError: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    func validate(
        _ endpoint: DownloadEndpoint, response: HTTPURLResponse, metadata: HTTPResponse, rules: ResponseRules?
    ) throws(UlakError) {
        let status = response.statusCode
        // V1 publishes complete files only and has no range assembly.
        guard !(204...206).contains(status) else { throw UlakError(.file, statusCode: status) }
        let success = (200..<300).contains(status)
        let mime = response.mimeType?.lowercased() ?? ""
        guard success, !mime.isEmpty, endpoint.contentTypes.contains(mime) else {
            let json = mime == "application/json" || mime == "text/json" || mime.hasSuffix("+json")
            guard !success || json else { throw UlakError(.file, statusCode: status) }
            let body: Data
            do {
                let reader = try FileHandle(forReadingFrom: file)
                defer { try? reader.close() }
                body = try reader.read(upToCount: 65_536) ?? Data()
            } catch {
                throw UlakError(.file, statusCode: status, underlyingError: error)
            }
            throw UlakError(
                success ? .business : .file, statusCode: status, responseData: body,
                underlyingError: rules?.mapError(metadata.replacingData(body))
            )
        }

        do {
            try endpoint.validate?(file, response)
        } catch {
            throw UlakError(
                error is CancellationError ? .cancelled : .business,
                statusCode: status, underlyingError: error
            )
        }
    }

    func publish() throws(UlakError) -> URL {
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        // The preflight check cannot protect against a concurrent writer.
        guard renamex_np(file.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw UlakError(.file, underlyingError: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
        }
        return destination
    }
}
