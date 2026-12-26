## FujiKit 0.5.1

**For photographers** — The [Darkroom Mac preview](https://github.com/maam00/fujikit/tree/v0.5.1/Apps/Darkroom) compares camera-rendered looks and exports photos in pick order as stories, posts or magazine spreads. Download the Darkroom ZIP for Apple silicon. The build is ad hoc signed and has no Developer ID notarization. See the [source build instructions](https://github.com/maam00/fujikit/tree/v0.5.1/Apps/Darkroom) if macOS blocks it. The app supports JPEG and PNG review without a camera. Its X100VI USB workflow has been tested in simulation only.

**For camera owners** — Try `fuji qualify-guide --rehearse` offline. The [supervised guide](https://github.com/maam00/fujikit/blob/v0.5.1/docs/QUALIFICATION-GUIDE.md) can resume at the power cycle. Live testing temporarily changes the last slot and requires explicit confirmation. A changed slot now stops the guide for manual review. An interrupted restore cannot qualify a camera.

**For developers** — [Recipe Exchange v1](https://github.com/maam00/fujikit/blob/v0.5.1/docs/RECIPE-EXCHANGE.md) includes the JSON schema, sample vectors, Swift API and offline `fuji recipe-check` command. The [Swift starter](https://github.com/maam00/fujikit/tree/v0.5.1/examples/SDKStarter) demonstrates a reversible C7 change using a mock. RAW conversion now rejects ambiguous camera object lists and provides a pre-cleanup save callback.

No new hardware has been added to the verified write list.
