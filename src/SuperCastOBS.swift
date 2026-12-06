import Foundation

// Swift side of the OBS source. Owns one CaptureEngine thread per OBS source,
// restarts it on failure / signal loss, and forwards frames + PCM into libobs
// through the C functions declared in sc_bridge.h.

private func obsLog(_ level: Int32, _ message: String) {
    message.withCString { sc_obs_log(level, $0) }
    DebugLog.line("obs: \(message)")
}

/// Audio timestamps from a sample counter anchored to the libobs clock.
/// USB delivers 10 ms packets with scheduling jitter; stamping each with "now"
/// would make OBS resample/jitter. Counting samples gives a smooth clock; if it
/// drifts > 40 ms from wall time (device clock ≠ host clock, or a gap) it re-anchors.
private final class AudioClock {
    private var base: UInt64 = 0
    private var samples: UInt64 = 0
    private(set) var rate: UInt64 = 48_000

    func reset(rate: Int) {
        self.rate = UInt64(max(rate, 8_000))
        base = 0
        samples = 0
    }

    func stamp(frames: Int) -> UInt64 {
        let now = sc_obs_now_ns()
        let dur = UInt64(frames) * 1_000_000_000 / rate
        let expectedStart = now &- dur
        if base == 0 {
            base = expectedStart
            samples = 0
        }
        var ts = base &+ samples * 1_000_000_000 / rate
        if abs(Int64(bitPattern: ts &- expectedStart)) > 40_000_000 {
            base = expectedStart
            samples = 0
            ts = base
        }
        samples += UInt64(frames)
        return ts
    }
}

final class OBSSourceEngine: @unchecked Sendable {
    private let ctx: UnsafeMutableRawPointer
    private let lock = NSLock()
    private var config: CaptureEngine.Config
    private var stopBox = StopBox()
    private var done: DispatchSemaphore?

    init(ctx: UnsafeMutableRawPointer, audioInput: Int32, resolution: Int32) {
        self.ctx = ctx
        config = CaptureEngine.Config(
            resolution: Self.resolution(resolution),
            audioInput: audioInput == 1 ? .line : .hdmi,
            noFrameTimeout: 3.0
        )
    }

    static func resolution(_ v: Int32) -> CaptureResolution {
        switch v {
        case 1: return .p1080
        case 2: return .p720
        case 3: return .p480
        case 4: return .p576
        case 5: return .vga
        default: return .auto
        }
    }

    func start() {
        lock.lock()
        let box = StopBox()
        stopBox = box
        let sem = DispatchSemaphore(value: 0)
        done = sem
        let cfg = config
        lock.unlock()
        let thread = Thread { [self] in
            supervise(stop: box, config: cfg)
            sem.signal()
        }
        thread.name = "supercast-obs-capture"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Stop and join. Teardown normally finishes in < 0.5 s.
    func stopAndWait() {
        lock.lock()
        let box = stopBox
        let sem = done
        done = nil
        lock.unlock()
        box.value = true
        if let sem, sem.wait(timeout: .now() + 10) == .timedOut {
            obsLog(1, "capture thread did not stop within 10 s")
        }
    }

    func update(audioInput: Int32, resolution: Int32) {
        let ai: AudioInputSource = audioInput == 1 ? .line : .hdmi
        let res = Self.resolution(resolution)
        lock.lock()
        let changed = ai != config.audioInput || res != config.resolution
        config.audioInput = ai
        config.resolution = res
        lock.unlock()
        guard changed else { return }
        obsLog(0, "settings changed (audio=\(ai.rawValue) resolution=\(res.rawValue)) — restarting capture")
        stopAndWait()
        start()
    }

    /// Run the engine; on failure wait and retry until stopped (device busy in
    /// another app, cable unplugged, source changed resolution…).
    private func supervise(stop: StopBox, config: CaptureEngine.Config) {
        var attempt = 0
        while !stop.value {
            attempt += 1
            let clock = AudioClock()
            let ctx = self.ctx
            var cb = CaptureEngine.Callbacks()
            cb.status = { DebugLog.line("obs: status \($0)") }
            cb.geometry = { geo in obsLog(0, "signal \(geo.label)") }
            cb.audioRate = { rate in clock.reset(rate: rate) }
            cb.streaming = { obsLog(0, "streaming (attempt \(attempt))") }
            cb.video = { buf, w, h in
                guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return }
                sc_obs_output_video(ctx, base, UInt32(w), UInt32(h))
            }
            cb.audio = { ptr, len in
                let frames = len / 4
                guard frames > 0 else { return }
                let ts = clock.stamp(frames: frames)
                sc_obs_output_audio(ctx, ptr, UInt32(frames), UInt32(clock.rate), ts)
            }
            var lastStatsLog = Date.distantPast
            cb.stats = { st in
                let now = Date()
                guard now.timeIntervalSince(lastStatsLog) >= 10 else { return }
                lastStatsLog = now
                DebugLog.line(String(
                    format: "obs: %.1f MB/s frames=%d sync=%d mism=%d broken=%d audio=%.1f KB/s",
                    st.videoMBps, st.frames, st.syncHits, st.mismatch, st.broken, st.audioKBps
                ))
            }

            let engine = CaptureEngine(config: config, callbacks: cb)
            do {
                try engine.run(stop: stop)
            } catch {
                if stop.value { break }
                obsLog(1, "capture stopped: \(error.localizedDescription) — retrying in 2 s")
            }
            // Interruptible back-off.
            let until = Date().addingTimeInterval(2.0)
            while !stop.value, Date() < until {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        obsLog(0, "capture closed")
    }
}

// MARK: - C entry points (declared in sc_bridge.h)

@_cdecl("sc_engine_module_init")
public func sc_engine_module_init(_ logPath: UnsafePointer<CChar>?) {
    if let logPath { DebugLog.path = String(cString: logPath) }
}

@_cdecl("sc_engine_create")
public func sc_engine_create(_ ctx: UnsafeMutableRawPointer?, _ audioInput: Int32, _ resolution: Int32)
    -> UnsafeMutableRawPointer?
{
    guard let ctx else { return nil }
    let engine = OBSSourceEngine(ctx: ctx, audioInput: audioInput, resolution: resolution)
    engine.start()
    return Unmanaged.passRetained(engine).toOpaque()
}

@_cdecl("sc_engine_update")
public func sc_engine_update(_ handle: UnsafeMutableRawPointer?, _ audioInput: Int32, _ resolution: Int32) {
    guard let handle else { return }
    let engine = Unmanaged<OBSSourceEngine>.fromOpaque(handle).takeUnretainedValue()
    engine.update(audioInput: audioInput, resolution: resolution)
}

@_cdecl("sc_engine_destroy")
public func sc_engine_destroy(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else { return }
    let engine = Unmanaged<OBSSourceEngine>.fromOpaque(handle).takeRetainedValue()
    engine.stopAndWait()
}
