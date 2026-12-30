# Upload documents and validate downloads

Use the calling task to manage foreground transfers and publish files only after validation.

## Upload several parts

Keep local sources readable until `upload` returns. The client streams file parts into a staged multipart body and sets the boundary. Choose `EmptyResponse` if the server answers with a 204.

```swift
import Foundation
import UlakCore

func submit(
    client: any HTTPClient, id: String, preview: Data, original: URL,
    report: @escaping @Sendable (TransferProgress) -> Void
) async throws(UlakError) {
    let request = Endpoint<EmptyResponse>.post("/documents")
        .auth(.required)
        .body(.multipart([
            .text(name: "id", value: id),
            .data(name: "preview", data: preview,
                  filename: "preview.jpg", contentType: "image/jpeg"),
            .file(name: "original", url: original, contentType: "application/pdf")
        ]))
    _ = try await client.upload(request, progress: report)
}
```

A `@Sendable` callback can run off the main actor. Hop to the main actor before changing UI state. Display `bytesTransferred` or an indeterminate indicator when `fractionCompleted` is `nil`. On a new `attempt`, restart the counters. Only a successful async return confirms completion.

## Inspect a staged file

Use an existing writable directory and a new filename. Supply accepted MIME types and inspect the temporary file in the validator. This example checks a PDF prefix without reading the entire document into memory.

```swift
enum DocumentError: Error { case invalidHeader }

func statement(client: any HTTPClient, destination: URL) async throws(UlakError) -> URL {
    let pdf = DownloadEndpoint(
        .get("/statement").auth(.required),
        contentTypes: ["application/pdf"]
    ) { file, _ in
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        guard try reader.read(upToCount: 5) == Data("%PDF-".utf8) else {
            throw DocumentError.invalidHeader
        }
    }
    return try await client.download(pdf, to: destination)
}
```

An HTTP 200 JSON error in place of a PDF produces a business failure. The error mapper can inspect up to 64 KiB of the rejected response. If the expected file is itself JSON, use the validator to distinguish data from error envelopes. File downloads have a separate validation path from in-memory response transformations.

An existing file causes a file error and remains in place. Cancel the calling task to stop a transfer. V1 supports foreground transfers without pause, resume, or guaranteed background completion.
