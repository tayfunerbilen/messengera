import CryptoKit
import EraCore
import Foundation

enum WhisperModel {
    static let source = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin")!
    static let checksum = "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"
    static let size: Int64 = 1_624_555_275

    static func sha256(of file: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let d = try h.read(upToCount: 8 << 20), !d.isEmpty else { return false }
            hash.update(data: d)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Continues a partial download, checks the content and only then puts the file in place.
    static func download(from url: URL = source, to target: URL, checksum: String = checksum, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let part = target.appendingPathExtension("part")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        try await Fetch(file: part, progress: progress).run(url)
        guard try sha256(of: part) == checksum else {
            try? FileManager.default.removeItem(at: part)
            throw EraFailure(tx("The downloaded model is damaged. Try again.", tr: "İnen model dosyası bozuk. Tekrar dene."))
        }
        guard rename(part.path, target.path) == 0 else { throw EraFailure(tx("The model couldn't be moved into place: \(target.path)", tr: "Model yerine konamadı: \(target.path)")) }
    }

    private final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let handle: FileHandle
        private var have: Int64
        private var total: Int64 = 0
        private let progress: @Sendable (Int64, Int64) -> Void
        private var done: CheckedContinuation<Void, Error>?
        private var problem: Error?

        init(file: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) throws {
            handle = try FileHandle(forWritingTo: file)
            have = Int64(try handle.seekToEnd())
            self.progress = progress
        }

        func run(_ url: URL) async throws {
            var r = URLRequest(url: url)
            if have > 0 { r.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
            r.timeoutInterval = 60
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate(); try? handle.close() }
            try await withCheckedThrowingContinuation { c in
                done = c
                session.dataTask(with: r).resume()
            }
        }

        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 206: break
            // The server ignored the range: start over.
            case 200: do { try handle.truncate(atOffset: 0); have = 0 } catch { problem = error; return .cancel }
            // Everything is here already.
            case 416: return .cancel
            default: problem = EraFailure(tx("The model couldn't be downloaded (HTTP \(code)).", tr: "Model indirilemedi (HTTP \(code)).")); return .cancel
            }
            total = have + max(0, response.expectedContentLength)
            return .allow
        }
        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            do { try handle.write(contentsOf: data) } catch { problem = EraFailure(tx("Couldn't write to the disk. It may be full.", tr: "Diske yazılamadı. Yer kalmamış olabilir.")); dataTask.cancel(); return }
            have += Int64(data.count)
            progress(have, total)
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let isComplete = (task.response as? HTTPURLResponse)?.statusCode == 416
            if let problem { done?.resume(throwing: problem) }
            else if error != nil, !isComplete { done?.resume(throwing: EraFailure(tx("The download was cut off. Run the command again to pick up where it stopped.", tr: "İndirme yarıda kaldı. Tekrar çalıştırırsan kaldığı yerden sürer."))) }
            else { done?.resume() }
            done = nil
        }
    }
}
