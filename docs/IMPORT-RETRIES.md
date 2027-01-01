# Reuse gallery previews and retry failed downloads

Requires FujiKit 0.11.0 or later.

If your app already fetched previews for a selection, pass those JPEGs to the importer. Keep the source open while the user reviews the results.

```swift
import Foundation
import FujiKit

func saveSelection(_ selected: [ImportItem], previews: [ImportItem: Data],
                   source: any PhotoSource, library: ImportLibrary) async throws -> ImportSummary {
    var options = ImportOptions()
    options.cachedThumbnails = await ImportThumbnailCache(for: source, thumbnails: previews)
    options.requireOriginal = true
    return try await PhotoImporter.importItems(selected, from: source, into: library, options: options)
}
```

Use the exact items from this listing as keys, including any deferred sizes. A missing preview, an incomplete JPEG marker pair or a cache from another session falls back to the source. The usual `thumbnail` event gives you the saved URL. With caching enabled, preview filenames use a content digest so two files called `DSCF0001.JPG` can have separate previews.

When the user chooses **Retry**, pass the latest result back to the same source and library.

```swift
if !result.failedItems.isEmpty {
    result = try await PhotoImporter.retryFailed(result, from: source, into: library)
}
```

- Each call tries the failed files once. It skips successful files, preview-only errors, cancellations and files the importer never attempted. Check `interrupted` separately for unfinished selections.
- Retries keep the original-size requirement, skip listing and previews, and compare downloaded bytes before discarding a possible duplicate. Use the latest result to avoid transferring the same files again.
- A different source, a changed camera session or a changed transfer size requires a fresh selection. For a custom `PhotoSource`, use a new instance for each card or session. A filename or handle alone cannot identify a card.
- The caller owns the session. Call `await source.close()` when finished.

This workflow was inspired by [Koma’s gallery and transfer service](https://github.com/danielzmeow/Koma/blob/9d3afea2d2de356726d9f362d359e00660f51eba/Koma/Services/FujiKit/PhotoTransferService.swift#L1418-L1455). See [import options](IMPORT.md) for the underlying transfer routes.
