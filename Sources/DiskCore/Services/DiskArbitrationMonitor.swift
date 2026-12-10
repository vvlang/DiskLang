import Foundation
import DiskArbitration

/// Observes macOS DiskArbitration events (disk attach, detach, partition/mount changes)
/// and triggers a debounced callback so the UI refreshes automatically.
public final class DiskArbitrationMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.aiyeon.disklang.diskarbitration")
    private let state: CallbackState

    private final class CallbackState: @unchecked Sendable {
        let queue: DispatchQueue
        var session: DASession?
        var debounceWorkItem: DispatchWorkItem?
        var onChange: (@Sendable () -> Void)?
        var isStopped = true

        init(queue: DispatchQueue) {
            self.queue = queue
        }
    }

    public init() {
        self.state = CallbackState(queue: queue)
    }

    public func start(onChange: @escaping @Sendable () -> Void) {
        queue.sync {
            stopLocked()
            state.onChange = onChange
            state.isStopped = false

            guard let session = DASessionCreate(kCFAllocatorDefault) else { return }
            state.session = session

            // Pass a retained pointer to `CallbackState` (not `self`) so `deinit` cannot cause use-after-free.
            let context = Unmanaged.passUnretained(state).toOpaque()

            DARegisterDiskAppearedCallback(session, nil, Self.diskAppearedCallback, context)
            DARegisterDiskDisappearedCallback(session, nil, Self.diskDisappearedCallback, context)
            DARegisterDiskDescriptionChangedCallback(session, nil, nil, Self.diskChangedCallback, context)

            DASessionSetDispatchQueue(session, queue)
        }
    }

    public func stop() {
        queue.sync {
            stopLocked()
        }
    }

    private func stopLocked() {
        state.isStopped = true
        state.debounceWorkItem?.cancel()
        state.debounceWorkItem = nil
        if let session = state.session {
            let context = Unmanaged.passUnretained(state).toOpaque()
            DAUnregisterCallback(session, unsafeBitCast(Self.diskAppearedCallback, to: UnsafeMutableRawPointer.self), context)
            DAUnregisterCallback(session, unsafeBitCast(Self.diskDisappearedCallback, to: UnsafeMutableRawPointer.self), context)
            DAUnregisterCallback(session, unsafeBitCast(Self.diskChangedCallback, to: UnsafeMutableRawPointer.self), context)
            DASessionSetDispatchQueue(session, nil)
        }
        state.session = nil
        state.onChange = nil
    }

    private static let diskAppearedCallback: DADiskAppearedCallback = { _, ctx in
        guard let ctx else { return }
        let st = Unmanaged<CallbackState>.fromOpaque(ctx).takeUnretainedValue()
        DiskArbitrationMonitor.scheduleNotify(state: st)
    }

    private static let diskDisappearedCallback: DADiskDisappearedCallback = { _, ctx in
        guard let ctx else { return }
        let st = Unmanaged<CallbackState>.fromOpaque(ctx).takeUnretainedValue()
        DiskArbitrationMonitor.scheduleNotify(state: st)
    }

    private static let diskChangedCallback: DADiskDescriptionChangedCallback = { _, _, ctx in
        guard let ctx else { return }
        let st = Unmanaged<CallbackState>.fromOpaque(ctx).takeUnretainedValue()
        DiskArbitrationMonitor.scheduleNotify(state: st)
    }

    private static func scheduleNotify(state: CallbackState) {
        guard !state.isStopped else { return }
        state.debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak state] in
            guard let state, !state.isStopped, let callback = state.onChange else { return }
            DispatchQueue.global(qos: .utility).async {
                callback()
            }
        }
        state.debounceWorkItem = item
        state.queue.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    deinit {
        stop()
    }
}
