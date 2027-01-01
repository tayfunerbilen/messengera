#if DEBUG
import EraCore
import UIKit

/// The answers of a Mac for the file browser: `-demo info-project-<tree|code|markdown|picture|secret|search>`.
/// With `-demoProject <path>` a folder of this Mac instead of the sample, with what the service would leave out still in it.
enum ProjectDemo {
    private static let sample: [(path: String, text: String)] = [
        ("src/pages/\(tx("refund", tr: "iade")).ts", """
        import { Order } from "../models/order"

        /** \(tx("Required by law: 14 days.", tr: "Yasal süre 14 gün.")) */
        const LIMIT = 14

        export async function refund(order: Order, reason?: string): Promise<boolean> {
          const days = (Date.now() - order.paidAt) / 86_400_000
          if (days > LIMIT) return false // \(tx("too late", tr: "süre geçti"))

          await fetch(`/api/orders/${order.id}/refund`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ reason: reason ?? "other", amount: order.total }),
          })
          return true
        }

        """),
        ("src/pages/\(tx("Home", tr: "AnaSayfa")).tsx", "export default function Home() {\n  return <main className=\"home\">…</main>\n}\n"),
        ("src/models/order.ts", "export type Order = { id: string; total: number; paidAt: number }\n"),
        ("src/styles/\(tx("colors", tr: "renkler")).css", ":root {\n  --brand: #0866ff;\n}\n"),
        ("public/images/logo.png", ""), ("public/images/\(tx("cover", tr: "kapak")).png", ""),
        ("docs/guides/\(tx("release", tr: "yayin")).md", tx("# Release\n\n1. Run the tests\n2. Build\n3. Publish", tr: "# Yayın\n\n1. Testleri çalıştır\n2. Derle\n3. Yayınla")),
        ("package.json", "{\n  \"name\": \"website\",\n  \"version\": \"2.1.0\",\n  \"private\": true,\n  \"scripts\": { \"dev\": \"vite\", \"test\": \"vitest\" }\n}\n"),
        ("README.md", tx("# Website\n\nThe new homepage of the shop.\n\n## Start\n\n```bash\nnpm install\nnpm run dev\n```\n\n| Page | State |\n| --- | --- |\n| Home | done |\n| Refund | in test |\n\n- [x] Design\n- [ ] Translation\n", tr: "# Web sitesi\n\nMağazanın yeni ana sayfası.\n\n## Başlangıç\n\n```bash\nnpm install\nnpm run dev\n```\n\n| Sayfa | Durum |\n| --- | --- |\n| Ana sayfa | bitti |\n| İade | denemede |\n\n- [x] Tasarım\n- [ ] Çeviri\n")),
        (".env", ""), (".gitignore", "node_modules\ndist\n"),
    ]
    private static var folder: String? { UserDefaults.standard.string(forKey: "demoProject") }
    private static var code: String { sample[0].path }

    /// What is open when the tree appears.
    static var open: Set<String> { Demo.screen?.hasPrefix("info-project") == true && folder == nil ? ["src", "src/pages"] : [] }
    static var file: String? {
        switch Demo.screen {
        case "info-project-code": code
        case "info-project-markdown": "README.md"
        case "info-project-picture": "public/images/logo.png"
        case "info-project-secret": ".env"
        default: nil
        }
    }

    static func answer(_ q: FileQuery, images: ImageStore) async -> FileReport {
        guard let path = q.path else { return FileReport(q, .tree, text: (folder.map(list) ?? sample.map(\.path)).joined(separator: "\n")) }
        if path.name.hasPrefix(".env") { return FileReport(q, .secret) }
        let data = if let folder { FileManager.default.contents(atPath: folder + "/" + path) }
            else if path.ending == "png" { Demo.picture(path.contains("logo") ? 1 : 2)?.pngData() }
            else { sample.first { $0.path == path }.map { Data($0.text.utf8) } }
        guard let data else { return FileReport(q, .gone) }
        func kept(_ mime: String, _ size: CGSize? = nil) async -> Attachment {
            let id = UUID().uuidString.lowercased()
            try? await images.keep(data, as: id)
            return Attachment(id: id, number: 1, name: path.name, mime: mime, size: data.count, width: size.map { Int($0.width) }, height: size.map { Int($0.height) })
        }
        if ["png", "jpg", "jpeg"].contains(path.ending), let image = UIImage(data: data) { return FileReport(q, .picture, file: await kept(path.ending == "png" ? "image/png" : "image/jpeg", image.size), size: data.count) }
        if path.ending == "pdf" { return FileReport(q, .document, file: await kept("application/pdf"), size: data.count) }
        guard !data.prefix(8000).contains(0), let text = String(data: data, encoding: .utf8) else { return FileReport(q, .other) }
        return FileReport(q, .text, text: text, size: data.count)
    }

    private static func list(_ folder: String) -> [String] {
        guard let all = FileManager.default.enumerator(atPath: folder) else { return [] }
        var out: [String] = []
        while let p = all.nextObject() as? String {
            if all.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                if p.name.hasPrefix(".") || ["node_modules", "build", "dist", "DerivedData"].contains(p.name) { all.skipDescendants() }
            } else if p.name != ".DS_Store" { out.append(p) }
        }
        return out.sorted()
    }
}
#endif
