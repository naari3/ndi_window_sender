//
//  App.swift
//  メニューバー常駐 (SwiftUI MenuBarExtra) アプリ。
//

import SwiftUI

/// AppState と CaptureEngine を1度だけ生成して保持する。
/// (App struct の body 内で生成すると body 再評価のたびに副作用が走るため AppDelegate に逃がす)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    lazy var engine = CaptureEngine(appState: appState)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // engine を確実に生成 (ピッカー observer 登録などの初期化を起動時に済ませる)
        _ = engine
    }
}

@main
struct NDIWindowSenderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(appState: delegate.appState, engine: delegate.engine)
        } label: {
            Image(systemName: delegate.appState.isSending
                  ? "dot.radiowaves.left.and.right"
                  : "rectangle.on.rectangle")
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct MenuContent: View {
    @ObservedObject var appState: AppState
    let engine: CaptureEngine

    var body: some View {
        // ステータス
        Text("ソース: \(appState.sourceName)")
        Text("ウィンドウ: \(appState.windowTitle)")
        Text("解像度: \(appState.resolutionText)")
        Text("FPS: \(appState.fpsText)")
        if let err = appState.lastError {
            Text("⚠️ \(err)")
        }

        Divider()

        Button(appState.isSending ? "送出するウィンドウを変更…" : "ウィンドウを選択して送出開始…") {
            engine.presentPicker()
        }

        if appState.isSending {
            Button("送出を停止") {
                Task { await engine.stop() }
            }
        }

        Divider()

        Link("Powered by NDI® — ndi.video", destination: URL(string: "https://ndi.video")!)

        Button("終了") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
