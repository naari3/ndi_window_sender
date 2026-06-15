//
//  CaptureSessionManager.swift
//  複数の送出系統 (CaptureSession) を束ねる司令塔。
//  SCContentSharingPicker はアプリ唯一のシングルトンなので、observer は Manager だけが持つ。
//

import Foundation
import ScreenCaptureKit
import Combine

@MainActor
final class CaptureSessionManager: NSObject, ObservableObject {
    @Published private(set) var sessions: [CaptureSession] = []

    private let appState: AppState

    // 「新規セッション追加用」のピッカーを開いている最中フラグ。
    // observer の for:stream==nil が「新規選択」かを判別するために使う。
    private var pendingNewSession = false

    init(appState: AppState) {
        self.appState = appState
        super.init()
        SCContentSharingPicker.shared.add(self)
        // 複数の無関連ストリームを許可 (デフォルトの上限に縛られないように)。
        SCContentSharingPicker.shared.maximumStreamCount = nil
    }

    // MARK: - UI 操作

    /// 「セッションを追加…」: 新規選択用にピッカーを開く。
    func presentPickerForNewSession() {
        pendingNewSession = true
        configurePickerDefault()
        SCContentSharingPicker.shared.isActive = true
        SCContentSharingPicker.shared.present()
    }

    /// 各行「対象を変更…」: そのセッションのストリーム向けにピッカーを開く。
    func presentPicker(for session: CaptureSession) {
        configurePickerDefault()
        SCContentSharingPicker.shared.isActive = true
        if let stream = session.underlyingStream {
            SCContentSharingPicker.shared.present(for: stream)
        } else {
            // ストリーム未生成 (対象未確定) の場合は新規選択として扱い、この行に結びつける。
            pendingTargetSession = session
            pendingNewSession = true
            SCContentSharingPicker.shared.present()
        }
    }

    /// 各行「削除」: 停止して配列から除去。
    func remove(_ session: CaptureSession) async {
        await session.stop()
        sessions.removeAll { $0 === session }
    }

    /// 名前編集確定: 新ソース名で作り直す。
    func rename(_ session: CaptureSession, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != session.state.sourceName else { return }
        // 他セッションと衝突しない名前にする。
        guard !sessions.contains(where: { $0 !== session && $0.state.sourceName == trimmed }) else {
            session.state.lastError = "同名のソースが既にあります"
            return
        }
        session.state.sourceName = trimmed
        if session.state.isSending {
            await session.restartForRename()
        }
    }

    /// アプリ終了時: 全系統を停止。
    func stopAll() async {
        for session in sessions {
            await session.stop()
        }
        sessions.removeAll()
    }

    // MARK: - 内部

    // present(for:) が使えず新規扱いにした既存セッション (対象未確定の再選択)。
    private var pendingTargetSession: CaptureSession?

    private func configurePickerDefault() {
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow, .singleDisplay]
        SCContentSharingPicker.shared.defaultConfiguration = config
    }

    private func makeSession() -> CaptureSession {
        let name = uniqueSourceName()
        let st = SessionState(sourceName: name)
        let session = CaptureSession(state: st)
        session.onStopped = { [weak self] s in
            // 予期せぬ停止時: 行は残し「(未選択)」状態にする (ユーザーが変更/削除で対処)。
            self?.objectWillChange.send()
            _ = s
        }
        sessions.append(session)
        return session
    }

    private func uniqueSourceName() -> String {
        let existing = Set(sessions.map { $0.state.sourceName })
        var n = appState.nextSessionNumber
        var name = "NDI Window Sender \(n)"
        while existing.contains(name) {
            n += 1
            name = "NDI Window Sender \(n)"
        }
        appState.nextSessionNumber = n + 1
        return name
    }
}

// MARK: - SCContentSharingPickerObserver

extension CaptureSessionManager: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker,
                                          didUpdateWith filter: SCContentFilter,
                                          for stream: SCStream?) {
        Task { @MainActor in
            if let stream, let session = sessions.first(where: { $0.underlyingStream === stream }) {
                // 既存系統の対象変更。
                await session.applyFilter(filter)
            } else if let target = pendingTargetSession {
                // 対象未確定だった既存行への選択。
                pendingTargetSession = nil
                pendingNewSession = false
                await target.applyFilter(filter)
            } else if pendingNewSession {
                // 新規セッション。
                pendingNewSession = false
                let session = makeSession()
                await session.applyFilter(filter)
            }
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker,
                                          didCancelFor stream: SCStream?) {
        Task { @MainActor in
            pendingNewSession = false
            pendingTargetSession = nil
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        NSLog("Picker start failed: \(error.localizedDescription)")
    }
}
