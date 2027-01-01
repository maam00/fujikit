# Schedule RAW previews and exports

Requires FujiKit 0.11.0 or later.

Keep one `RenderQueue` and one [`SharedCameraSession`](SHARED-SESSION.md) per camera.
Submit the whole operation to the queue, including the upload and save. This lets
an editor skip obsolete slider positions while a conversion is running.

```swift
import Foundation
import FujiKit

func preview(_ raf: Data, settings: RenderSettings, on session: SharedCameraSession,
             queue: RenderQueue) async throws -> FujiRawConverter.RenderResult {
    try await queue.withRAW(.preview, on: session) { converter, _ in
        _ = try await converter.loadRaf(data: raf)
        let (image, _) = try await converter.render(settings, start: .zero)
        return image
    }
}
```

For a full export use `.export` and explicitly call
`converter.render(settings, start: .one, beforeCleanup: save)`. The queue kind
only affects scheduling. Have `save` verify and persist the bytes, throwing on
failure. If `image.cleanupUnconfirmed` is true, keep the result, inspect the
camera and reconnect before continuing.

## Which request runs next?

1. `.control` runs first in arrival order. To disconnect, call
   `try await queue.run(.control) { await session.close() }`. The queue waits for
   the active operation to finish. Pending requests on that session then throw
   `SharedCameraSessionError.closed`.
2. The queue keeps one waiting `.preview` and one waiting `.sample`, preferring
   the preview. Each new request replaces only its own kind. The displaced
   caller receives `RenderQueueError.superseded` and can skip updating the display.
3. `.export` requests run in arrival order. After two previews or samples while
   an export waits, the oldest export goes ahead of further interactive work.
   Controls always take priority.

Cancelling a waiting task throws `CancellationError`. A started operation finishes
and returns its own result or error, even after cancellation. Check that a preview
still matches the current edit before displaying it. Await each command in order.
Reentering the same queue throws `RenderQueueError.nestedRequest`. Avoid detached
work that waits for another turn.

The queue lives in memory and never retries operations. Use [batch development](BATCH-RAW.md)
for resumable exports. Run the [offline tests](../Tests/FujiKitTests/RenderQueueTests.swift)
with `swift test -j 3 --filter RenderQueueTests`.

Inspired by [Cassini’s render scheduling](https://github.com/charlesbeaumont/cassini/blob/v0.4.0/Sources/Cassini/Session/JobQueue.swift).
