//
//  NDISender.swift
//  選択ウィンドウの CVPixelBuffer(BGRA) を NDI 動画フレームとして送出する。
//
//  重要な制約 (SPEC「必ず守ること」):
//  - 色変換/リサイズなし: SCK の BGRA をそのまま BGRX として渡す。
//  - stride は width*4 と仮定せず CVPixelBufferGetBytesPerRow を line_stride_in_bytes に使う。
//  - async 送出のバッファ寿命: send_send_video_async_v2 は次の send までバッファを読み続けるため、
//    前フレームの CVPixelBuffer を Lock + retain したまま保持する二重バッファを実装する。
//

import CoreVideo
import Foundation

/// NDI 送出を担うクラス。すべての send は同一スレッド (CaptureEngine の出力キュー) から呼ぶ前提。
final class NDISender {
    private var sendInstance: NDIlib_send_instance_t?

    /// async 送出のため、NDI がまだ読んでいる可能性のある「前フレーム」を保持する二重バッファ。
    /// 次フレーム送出 (= 次の send 呼び出し) まで Lock + retain したままにする。
    private var inFlightBuffer: CVPixelBuffer?

    /// 送出 FPS (frame_rate_N / frame_rate_D)。60fps = 60/1。
    private let frameRateN: Int32
    private let frameRateD: Int32

    /// NDIlib_initialize はプロセスで1回。複数 Sender を作っても安全なよう参照カウントする。
    private static var initialized = false

    init?(sourceName: String, frameRateN: Int32 = 60, frameRateD: Int32 = 1) {
        self.frameRateN = frameRateN
        self.frameRateD = frameRateD

        if !NDISender.initialized {
            guard NDIlib_initialize() else {
                NSLog("NDIlib_initialize failed (unsupported CPU?)")
                return nil
            }
            NDISender.initialized = true
        }

        // p_ndi_name は send_create の間 valid である必要があるため strdup で確保し、destroy 時に解放する。
        let cName = strdup(sourceName)
        defer { free(cName) }

        var createSettings = NDIlib_send_create_t()
        createSettings.p_ndi_name = UnsafePointer(cName)
        createSettings.p_groups = nil
        createSettings.clock_video = true   // video を clock させて送出レートを安定化
        createSettings.clock_audio = false

        guard let instance = NDIlib_send_create(&createSettings) else {
            NSLog("NDIlib_send_create failed")
            return nil
        }
        sendInstance = instance
    }

    /// CVPixelBuffer (32BGRA) を NDI フレームとして async 送出する。
    /// 解像度・stride は毎フレーム buffer から読み、固定値を仮定しない。
    ///
    /// cropRect (px 単位) を渡すと、バッファ内のその部分矩形だけを送出する。
    /// ウィンドウキャプチャのサーフェスは実コンテンツより大きいことがあるため、
    /// コンテンツ矩形を crop することで「余白の黒帯なし・実サイズちょうど」で送る。
    /// stride はサーフェス行幅 (bytesPerRow) のまま据え置き、p_data を矩形左上にオフセットする。
    /// (NDI は line_stride_in_bytes の各行から先頭 xres ピクセルだけを読む)
    func send(pixelBuffer: CVPixelBuffer, cropRect: CGRect? = nil) {
        guard let sendInstance else { return }

        // 今回のバッファをロック (NDI が読み終わるまで保持する)。
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
            return
        }

        let bufWidth = CVPixelBufferGetWidth(pixelBuffer)
        let bufHeight = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        // crop 矩形をバッファ範囲内にクランプ。未指定ならバッファ全体。
        let crop = cropRect ?? CGRect(x: 0, y: 0, width: bufWidth, height: bufHeight)
        let ox = max(0, min(Int(crop.origin.x), bufWidth - 1))
        let oy = max(0, min(Int(crop.origin.y), bufHeight - 1))
        let w = max(2, min(Int(crop.width), bufWidth - ox))
        let h = max(2, min(Int(crop.height), bufHeight - oy))

        // 矩形左上のアドレス = base + oy*stride + ox*4 (BGRA は 4 bytes/px)。
        let offset = oy * bytesPerRow + ox * 4
        let cropped = baseAddress.advanced(by: offset)

        var frame = NDIlib_video_frame_v2_t()
        frame.xres = Int32(w)
        frame.yres = Int32(h)
        frame.FourCC = NDIlib_FourCC_type_BGRX   // 透過なし
        frame.frame_rate_N = frameRateN
        frame.frame_rate_D = frameRateD
        frame.picture_aspect_ratio = 0           // 0 = square pixels
        frame.frame_format_type = NDIlib_frame_format_type_progressive
        frame.timecode = Int64(NDIlib_send_timecode_synthesize)
        frame.p_data = cropped.assumingMemoryBound(to: UInt8.self)
        // stride は width*4 と仮定しない。サーフェスの実 bytesPerRow を据え置く。
        frame.line_stride_in_bytes = Int32(bytesPerRow)
        frame.p_metadata = nil

        NDIlib_send_send_video_async_v2(sendInstance, &frame)

        // ここで初めて「前フレーム」を解放できる (NDI は次フレームまで前を読んでいた)。
        releaseInFlight()
        // 今回のバッファを次の送出まで保持する。
        inFlightBuffer = pixelBuffer
    }

    /// 接続中の受信機があるか (ステータス表示用、任意)。
    func connectionCount() -> Int {
        guard let sendInstance else { return 0 }
        return Int(NDIlib_send_get_no_connections(sendInstance, 0))
    }

    /// 明示的に NDI センダーを破棄する。
    /// ARC の deinit 任せだと破棄が遅延し、再開時の send_create が「同名ソースが生存中」で
    /// 失敗することがあるため、stop 時に同期的に呼ぶ。冪等。
    func close() {
        guard let instance = sendInstance else { return }
        // NDI に最後の async 送出を完了させてから破棄する (nil フレームで内部バッファをフラッシュ)。
        NDIlib_send_send_video_async_v2(instance, nil)
        NDIlib_send_destroy(instance)
        sendInstance = nil
        releaseInFlight()
        // NDIlib_destroy はプロセス終了時のみ。ここでは呼ばない (再生成に備える)。
    }

    private func releaseInFlight() {
        if let prev = inFlightBuffer {
            CVPixelBufferUnlockBaseAddress(prev, .readOnly)
            inFlightBuffer = nil
        }
    }

    deinit {
        // 保険: close() が呼ばれていなければここで破棄する。
        close()
    }
}
