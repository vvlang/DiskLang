import Foundation
import DiskArbitration

/// Observes macOS DiskArbitration events (disk attach, detach, partition/mount changes)
/// and triggers a debounced callback so the UI refreshes automatically.
public final class DiskArbitrationMonitor: @unchecked Sendable {
    private var session: DASession?
    private let queue = DispatchQueue(label: "com.aiyeon.disklang.diskarbitration")
    private var debounceWorkItem: DispatchWorkItem?
    private var onChange: (@Sendable () -> Void)?

    public init() {}

    public func start(onChange: @escaping @Sendable () -> Void) {
        stop()
        self.onChange = onChange

        guard let session = DASessionCreate(kCFAllocatorDefault) else { return }
        self.session = session

        let context = Unmanaged.passUnretained(self).toOpaque()

        DARegisterDiskAppearedCallback(session, nil, { _, ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<DiskArbitrationMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.scheduleNotify()
        }, context)

        DARegisterDiskDisappearedCallback(session, nil, { _, ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<DiskArbitrationMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.scheduleNotify()
        }, context)

        DARegisterDiskDescriptionChangedCallback(session, nil, nil, { _, _, ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<DiskArbitrationMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.scheduleNotify()
        }, context)

        DASessionSetDispatchQueue(session, queue)
    }

    public func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        if let session {
            DASessionSetDispatchQueue(session, nil)
        }
        session = nil
        onChange = nil
    }

    private func scheduleNotify() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.onChange?()
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    deinit {
        stop()
    }
}
