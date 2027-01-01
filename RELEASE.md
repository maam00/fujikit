## FujiKit 0.11.0 · Retry failed imports and schedule RAW renders

### Reuse previews and retry only failed photos

If a transfer fails halfway through a selection, use `ImportSummary.failedItems` and `PhotoImporter.retryFailed` to retry the failed downloads on the same open source. Successful files stay put. The retry keeps the original-size requirement and skips another card listing. Pass an `ImportThumbnailCache` to reuse JPEG previews already fetched for the gallery.

[Swift example and session limits](https://github.com/maam00/fujikit/blob/v0.11.0/docs/IMPORT-RETRIES.md) · Inspired by [Koma](https://github.com/danielzmeow/Koma)

### Keep full exports in order while editing

Share one `RenderQueue` per camera. Moving a slider again replaces an older waiting preview. An active conversion finishes before the next operation starts. Camera controls go first, and a waiting export gets a turn after at most two more interactive renders. The queue lives in memory.

[Scheduling and cancellation example](https://github.com/maam00/fujikit/blob/v0.11.0/docs/RENDER-QUEUE.md) · Inspired by [Cassini](https://github.com/charlesbeaumont/cassini)

### Upgrade

Both changes are opt-in Swift APIs. Set your Swift package minimum to `0.11.0`. For the macOS CLI, run `brew upgrade maam00/tap/fuji` or `brew install maam00/tap/fuji`.

The X-E5 still-photo dial editor remains [experimental and offline](https://github.com/maam00/fujikit/blob/v0.11.0/docs/SETTINGS-FILE-MAP.md#x-e5-still-photo-dial-on-firmware-112). Camera write permissions are unchanged. The release workflow skips Darkroom packaging unless the tag matches the app version.
