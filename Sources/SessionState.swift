//
//  SessionState.swift
//  1つの NDI 送出系統 (セッション) の表示状態。
//

import Foundation
import Combine

@MainActor
final class SessionState: ObservableObject, Identifiable {
    let id = UUID()

    @Published var sourceName: String        // 一意な NDI ソース名 (連番/編集可能)
    @Published var isSending = false
    @Published var showsCursor = true        // キャプチャにマウスカーソルを合成するか
    @Published var targetLabel = "(未選択)"   // ウィンドウ / ディスプレイ
    @Published var width = 0
    @Published var height = 0
    @Published var fps = 0.0
    @Published var lastError: String?

    init(sourceName: String) {
        self.sourceName = sourceName
    }

    var resolutionText: String {
        width > 0 && height > 0 ? "\(width)×\(height)" : "—"
    }

    var fpsText: String {
        fps > 0 ? String(format: "%.1f fps", fps) : "—"
    }
}
