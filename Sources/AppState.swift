//
//  AppState.swift
//  アプリ全体の設定 (系統横断)。系統ごとの状態は SessionState が持つ。
//

import Foundation
import Combine

@MainActor
final class AppState: ObservableObject {
    /// 次に採番する NDI ソース名の連番 (削除しても再利用せずインクリメントのみ)。
    @Published var nextSessionNumber = 1
}
