import Foundation
import CoreServices

final class FolderWatcher {
    private let paths: [String]
    private let debounce: TimeInterval
    private let onChange: () -> Void
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?
    let queue = DispatchQueue(label: "co.stuntrocket.redpen-bar.folderwatcher")
    private let onQueue = DispatchSpecificKey<Void>()

    init(paths: [URL], debounce: TimeInterval = 0.4, onChange: @escaping () -> Void) {
        self.paths = paths.map(\.path)
        self.debounce = debounce
        self.onChange = onChange
        queue.setSpecific(key: onQueue, value: ())
    }

    func start() {
        var ctx = FSEventStreamContext(version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let me = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            me.schedule()
        }
        stream = FSEventStreamCreate(kCFAllocatorDefault, cb, &ctx,
            paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.2, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit { stop() }

    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        // `pending` belongs to the watcher queue. Syncing onto it also waits
        // out a callback still running, which holds an unretained self.
        // A callback that drops the last reference runs deinit on the queue
        // itself, where a sync would trap.
        if DispatchQueue.getSpecific(key: onQueue) != nil {
            cancelPending()
        } else {
            queue.sync { cancelPending() }
        }
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}
