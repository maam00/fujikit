import Foundation
import Testing
import FujiKit

private actor RenderLog {
    private(set) var events: [String] = []
    func mark(_ label: String) { events.append(label) }
}

@Suite("Camera render scheduling", .timeLimit(.minutes(1)))
struct RenderQueueTests {
    private func queued(_ count: Int, on queue: RenderQueue) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while await queue.queuedCount != count {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }

    @Test("Only pending jobs of the same interactive kind are replaced")
    func priorityAndSupersession() async throws {
        let queue = RenderQueue(), log = RenderLog()
        let started = SessionGate(), resume = SessionGate()
        let active = Task {
            try await queue.run(.preview) {
                await started.signal()
                await resume.wait()
                await log.mark("finished")
                return 42
            }
        }
        await started.wait()
        func submit(_ kind: RenderQueue.Kind, _ label: String) -> Task<Void, any Error> {
            Task { try await queue.run(kind) { await log.mark(label) } }
        }
        let exportA = submit(.export, "export A")
        try await queued(1, on: queue)
        let oldPreview = submit(.preview, "old preview")
        try await queued(2, on: queue)
        let oldSample = submit(.sample, "old sample")
        try await queued(3, on: queue)
        let exportB = submit(.export, "export B")
        try await queued(4, on: queue)
        let controlA = submit(.control, "control A")
        try await queued(5, on: queue)
        let controlB = submit(.control, "control B")
        try await queued(6, on: queue)
        let sample = submit(.sample, "sample")
        let preview = submit(.preview, "preview")
        await #expect(throws: RenderQueueError.superseded) { try await oldPreview.value }
        await #expect(throws: RenderQueueError.superseded) { try await oldSample.value }
        #expect(await queue.queuedCount == 6)
        #expect(await log.events.isEmpty)
        await resume.signal()
        #expect(try await active.value == 42)
        for job in [exportA, exportB, controlA, controlB, sample, preview] { try await job.value }
        #expect(await log.events == ["finished", "control A", "control B", "preview", "sample", "export A", "export B"])
        #expect(await queue.queuedCount == 0)
    }

    @Test("Continuous previews yield to exports, while controls stay first")
    func boundedPreviewBurst() async throws {
        let queue = RenderQueue(), log = RenderLog()
        let started = [SessionGate(), SessionGate(), SessionGate()]
        let resume = [SessionGate(), SessionGate(), SessionGate()]
        func preview(_ i: Int) -> Task<Void, any Error> {
            Task {
                try await queue.run(.preview) {
                    await started[i].signal()
                    await resume[i].wait()
                    await log.mark("preview \(i)")
                }
            }
        }
        let first = preview(0)
        await started[0].wait()
        let export = Task { try await queue.run(.export) { await log.mark("export") } }
        try await queued(1, on: queue)
        let second = preview(1)
        try await queued(2, on: queue)
        await resume[0].signal()
        await started[1].wait()
        let third = preview(2)
        try await queued(2, on: queue)
        await resume[1].signal()
        await started[2].wait()
        let last = Task { try await queue.run(.preview) { await log.mark("last") } }
        let control = Task { try await queue.run(.control) { await log.mark("control") } }
        try await queued(3, on: queue)
        await resume[2].signal()
        for job in [first, second, third, last, export, control] { try await job.value }
        #expect(await log.events == ["preview 0", "preview 1", "preview 2", "control", "export", "last"])
    }

    @Test("A cancelled waiter never runs and an operation error reaches only its own caller",
          arguments: [RenderQueue.Kind.preview, .sample, .control, .export])
    func cancelWaiter(_ kind: RenderQueue.Kind) async throws {
        let queue = RenderQueue()
        let started = SessionGate(), resume = SessionGate()
        let first = Task {
            try await queue.run(.control) {
                await started.signal()
                await resume.wait()
                throw CameraError.noCamera
            }
        }
        await started.wait()
        let cancelled = Task { try await queue.run(kind) { Issue.record("Cancelled operation ran") } }
        try await queued(1, on: queue)
        let last = Task { try await queue.run(.export) { 7 } }
        try await queued(2, on: queue)
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(await queue.queuedCount == 1)
        await resume.signal()
        await #expect(throws: CameraError.noCamera) { try await first.value }
        #expect(try await last.value == 7)
    }

    @Test("An already cancelled preview cannot displace a waiting preview")
    func cancelledBeforeEntry() async throws {
        let queue = RenderQueue()
        let started = SessionGate(), resume = SessionGate()
        let active = Task {
            try await queue.run(.control) {
                await started.signal()
                await resume.wait()
            }
        }
        await started.wait()
        let preview = Task { try await queue.run(.preview) { 5 } }
        try await queued(1, on: queue)
        let enter = SessionGate()
        let cancelled = Task {
            await enter.wait()
            _ = try await queue.run(.preview) { Issue.record("Cancelled operation ran") }
        }
        cancelled.cancel()
        await enter.signal()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        await resume.signal()
        try await active.value
        #expect(try await preview.value == 5)
    }

    @Test("Nesting through another queue or a child task fails instead of deadlocking")
    func nestedRequest() async throws {
        let outer = RenderQueue(), inner = RenderQueue()
        try await outer.run(.control) {
            try await inner.run(.control) {
                let child = Task { try await outer.run(.export) { Issue.record("Reentered queue") } }
                await #expect(throws: RenderQueueError.nestedRequest) { try await child.value }
            }
        }
        #expect(try await outer.run(.preview) { 10 } == 10)
    }

    @Test("Concurrent submissions never overlap across suspension points or lose exports")
    func concurrentSubmissions() async throws {
        let queue = RenderQueue(), log = RenderLog()
        let kinds: [RenderQueue.Kind] = [.export, .preview, .sample, .control]
        let jobs = 0..<128
        let completed = try await withThrowingTaskGroup(of: Int?.self) { group in
            for id in jobs {
                group.addTask {
                    let kind = kinds[id % kinds.count]
                    do {
                        return try await queue.run(kind) {
                            await log.mark(String(id))
                            await Task.yield()
                            await log.mark(String(id))
                            return id
                        }
                    } catch RenderQueueError.superseded where kind == .preview || kind == .sample {
                        return nil
                    }
                }
            }
            var finished: [Int] = []
            for try await id in group { if let id { finished.append(id) } }
            return finished
        }
        let events = await log.events
        try #require(events.count == completed.count * 2)
        for i in stride(from: 0, to: events.count, by: 2) {
            #expect(events[i] == events[i + 1])
        }
        let expected = jobs.filter { kinds[$0 % kinds.count] == .export }
        #expect(completed.sorted().filter { kinds[$0 % kinds.count] == .export } == expected)
    }

    @Test("The documented preview runs offline. Disconnect takes priority over a waiting export.")
    func previewAndDisconnect() async throws {
        func preview(_ raf: Data, settings: RenderSettings, on session: SharedCameraSession,
                     queue: RenderQueue) async throws -> FujiRawConverter.RenderResult {
            try await queue.withRAW(.preview, on: session) { converter, _ in
                _ = try await converter.loadRaf(data: raf)
                let (image, _) = try await converter.render(settings, start: .zero)
                return image
            }
        }

        let queue = RenderQueue(), camera = FakeRawConvCamera()
        let session = SharedCameraSession(transport: camera, rawTiming: .init(pollInterval: .zero))
        let image = try await preview(FakeRawConvCamera.tinyRAF(), settings: .init(clarity: 1), on: session, queue: queue)
        #expect(image.kind == .jpeg && !image.cleanupUnconfirmed)
        let started = SessionGate(), resume = SessionGate()
        let active = Task {
            try await queue.run(.control) {
                await started.signal()
                await resume.wait()
            }
        }
        await started.wait()
        let pending = Task {
            try await queue.withRAW(.export, on: session) { _, _ in Issue.record("Reopened after disconnect") }
        }
        try await queued(1, on: queue)
        let disconnect = Task { try await queue.run(.control) { await session.close() } }
        try await queued(2, on: queue)
        await resume.signal()
        try await active.value
        try await disconnect.value
        await #expect(throws: SharedCameraSessionError.closed) { try await pending.value }
        #expect(await camera.startValues == [0])
        #expect(await camera.closed)
    }

    @Test("Cancelling a started preview preserves cleanup and the next full render on the same session")
    func activeCancellation() async throws {
        let camera = FakeRawConvCamera(), queue = RenderQueue()
        let session = SharedCameraSession(transport: camera, rawTiming: .init(pollInterval: .zero))
        let uploaded = SessionGate(), resume = SessionGate()
        let active = Task {
            try await queue.withRAW(.preview, on: session) { converter, _ in
                let load = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF())
                await uploaded.signal()
                await resume.wait()
                try Task.checkCancellation()
                return try await converter.render(profile: load.profile, start: .zero)
            }
        }
        await uploaded.wait()
        let export = Task {
            try await queue.withRAW(.export, on: session) { converter, _ in
                let load = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF())
                return try await converter.render(profile: load.profile, start: .one)
            }
        }
        try await queued(1, on: queue)
        active.cancel()
        await resume.signal()
        #expect(try await active.value.kind == .jpeg)
        #expect(try await export.value.kind == .jpeg)
        #expect(await camera.startValues == [0, 1])
        #expect(await camera.deletedHandles.count == 2)
        await session.close()
    }
}
