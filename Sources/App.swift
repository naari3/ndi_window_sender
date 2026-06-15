//
//  App.swift
//  メニューバー常駐 (SwiftUI MenuBarExtra) アプリ。複数の NDI 送出系統を管理する。
//

import SwiftUI

/// AppState と Manager を1度だけ生成して保持する。
/// (App struct の body 内で生成すると body 再評価のたびに副作用が走るため AppDelegate に逃がす)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    lazy var manager = CaptureSessionManager(appState: appState)

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = manager   // ピッカー observer 登録などの初期化を起動時に済ませる
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 全系統をクリーンに停止する。
        let m = manager
        let sem = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await m.stopAll()
            sem.signal()
        }
        // 終了処理は短時間で完了する見込み。最大1秒だけ待つ。
        _ = sem.wait(timeout: .now() + 1.0)
    }
}

@main
struct NDIWindowSenderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(manager: delegate.manager)
        } label: {
            Image(systemName: delegate.manager.sessions.contains(where: { $0.state.isSending })
                  ? "dot.radiowaves.left.and.right"
                  : "rectangle.on.rectangle")
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct MenuContent: View {
    @ObservedObject var manager: CaptureSessionManager

    var body: some View {
        if manager.sessions.isEmpty {
            Text("送出中の系統はありません")
        } else {
            ForEach(manager.sessions) { session in
                SessionRow(session: session, state: session.state, manager: manager)
                Divider()
            }
        }

        Button("セッションを追加…") {
            manager.presentPickerForNewSession()
        }

        Divider()

        Link("Powered by NDI® — ndi.video", destination: URL(string: "https://ndi.video")!)

        Button("終了") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

/// 1系統ぶんのメニュー行。状態は SessionState を観測する。
private struct SessionRow: View {
    let session: CaptureSession
    @ObservedObject var state: SessionState
    let manager: CaptureSessionManager
    @State private var draft = ""

    var body: some View {
        // 状態表示
        Text("\(state.sourceName)")
        Text("  対象: \(state.targetLabel)  \(state.resolutionText)  \(state.fpsText)")
        if let err = state.lastError {
            Text("  ⚠️ \(err)")
        }

        // 名前編集 (メニュー内 TextField)。確定 (onSubmit) で作り直す。
        TextField("ソース名", text: $draft)
            .onAppear { draft = state.sourceName }
            .onSubmit {
                let name = draft
                Task { await manager.rename(session, to: name) }
            }

        Toggle("カーソルを表示", isOn: Binding(
            get: { state.showsCursor },
            set: { newValue in
                state.showsCursor = newValue
                Task { await session.applyCursorSetting() }
            }
        ))

        Button("対象を変更…") {
            manager.presentPicker(for: session)
        }
        Button("削除") {
            Task { await manager.remove(session) }
        }
    }
}
