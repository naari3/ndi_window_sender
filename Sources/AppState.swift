//
//  AppState.swift
//  メニューバーに表示するステータス (稼働状態 / ソース名 / 解像度 / 実FPS)。
//

import Foundation
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var isSending = false
    @Published var sourceName = "NDI Window Sender"
    // 送出対象の種別ラベル (ウィンドウ / アプリ / ディスプレイ)。個別名はピッカー由来では取得不可。
    @Published var targetLabel = "(未選択)"
    @Published var width = 0
    @Published var height = 0
    @Published var fps = 0.0
    @Published var lastError: String?

    var resolutionText: String {
        width > 0 && height > 0 ? "\(width)×\(height)" : "—"
    }

    var fpsText: String {
        fps > 0 ? String(format: "%.1f fps", fps) : "—"
    }
}
