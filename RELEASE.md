## FujiKit 0.8.1 · Batch RAW development and tethering tools

[Swift SDK](https://github.com/maam00/fujikit/tree/v0.8.1) · [Upgrade guide](https://github.com/maam00/fujikit/blob/v0.8.1/docs/UPGRADING.md) · [Projects using FujiKit](https://github.com/maam00/fujikit/blob/v0.8.1/docs/ECOSYSTEM.md)

This release ships the Swift package and an ad hoc signed Apple silicon CLI for macOS 15+. Darkroom is a separate optional app. Its [latest Mac preview is 0.7.1](https://github.com/maam00/fujikit/releases/tag/v0.7.1).

**Use 0.8.1 for Swift clients.** This patch addresses a Swift 6 concurrency diagnostic when compiling the batch renderer on macOS 26. It keeps the same public API and command syntax as 0.8.0.

### Try the CLI without a camera

```sh
brew install maam00/tap/fuji
fuji develop --rehearse --out ./sample-batch --json
fuji develop --rehearse --out ./sample-batch --json
fuji shoot --rehearse --dest ./frames --json
```

If you already installed the CLI through Homebrew, use `brew upgrade maam00/tap/fuji`.

- **[Batch RAW development](https://github.com/maam00/fujikit/blob/v0.8.1/docs/BATCH-RAW.md)** pairs RAFs and recipes, checks existing JPEGs and resumes unfinished work. The default for your files is an offline plan. Only `--camera` opts into a physical batch. The new batch path still needs a real-camera run.
- **[Tethered capture rehearsal](https://github.com/maam00/fujikit/blob/v0.8.1/docs/TETHER.md)** exercises focus, release and file-transfer failures with a simulated camera. `fuji shoot --inspect --json` separately reads USB capabilities. Physical shutter release is disabled.
- **RAW session checks** require an identified camera and confirmed RAW mode before upload. A busy read can retry. A write, trigger or deletion is never replayed.
- **[Portable firmware checks](https://github.com/maam00/fujikit/tree/v0.8.1/examples/usb_catalog)** distinguish verified USB slot records from community reports. No model or firmware gained write access.
- **[Wireless starter](https://github.com/maam00/fujikit/tree/v0.8.1/examples/WirelessStarter)** and **[recipe conformance tools](https://github.com/maam00/fujikit/tree/v0.8.1/conformance/recipe-v1)** let app developers test recovery and file exchange offline.

Thanks to [kostanye](https://github.com/kostanye/fujikit) for the original [batch](https://github.com/kostanye/fujikit/pull/4), [tether](https://github.com/kostanye/fujikit/pull/2) and [resume and USB mode](https://github.com/kostanye/fujikit/pull/6) work. The fork’s GFX100S test is documented as community evidence. Rehearsals generate placeholders and cannot establish camera color or hardware compatibility.
