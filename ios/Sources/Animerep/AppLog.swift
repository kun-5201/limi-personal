import SwiftUI
import UIKit

/// 软件内日志：落盘 Documents，重启保留；不记凭证/密码/token。
enum AppLog {
    private static let queue = DispatchQueue(label: "deadman.applog")
    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("deadman.log")
    }
    static func log(_ message: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(fmt.string(from: Date()))] \(message)\n"
        queue.async {
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: fileURL.path),
                   let handle = try? FileHandle(forWritingTo: fileURL) {
                    handle.seekToEndOfFile(); handle.write(data); try? handle.close()
                } else {
                    try? data.write(to: fileURL)
                }
            }
            // 上限约 2MB，超了截前半。
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let size = attrs[.size] as? Int, size > 2_000_000,
               let text = try? String(contentsOf: fileURL, encoding: .utf8) {
                try? String(text.suffix(1_000_000)).write(to: fileURL, atomically: true, encoding: .utf8)
            }
        }
    }
    static func read() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "暂无日志"
    }
    static func clear() { try? FileManager.default.removeItem(at: fileURL) }
}

struct AppLogView: View {
    @State private var text = ""
    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "暂无日志" : text)
                .font(.system(size: 11, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .textSelection(.enabled)
        }
        .navigationTitle("日志")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("复制") { UIPasteboard.general.string = text }
                ShareLink(item: text) { Text("导出") }
                Button("清空", role: .destructive) { AppLog.clear(); text = "" }
            }
        }
        .onAppear { text = AppLog.read() }
    }
}
