# Installing and packaging FujiKit Darkroom

## Install on an Apple silicon Mac

Use macOS 15 or later. Choose the newest [release](https://github.com/maam00/fujikit/releases) with a **Darkroom DMG** and its matching checksum. Some releases contain only the Swift SDK and CLI. The ZIP contains the same app. The separate `fuji` tarball is for terminal users.

1. Double-click the DMG and drag **FujiKit Darkroom** onto **Applications** in the disk image.
2. Eject the disk image. Launch **FujiKit Darkroom** from Applications.
3. Try a local folder of JPEGs before connecting a camera. See the [shoot guide](README.md) for the available workflows.

**Preview builds** use an ad hoc signature unless the release explicitly states otherwise. macOS may block an unnotarized download. Leave your security settings in place. If blocked, build from a reviewed checkout using Xcode 16 or later, or wait for a notarized release. A matching SHA-256 verifies that a file matches its published checksum. It does not authenticate the developer.

To check a download, put its matching `.sha256` file beside it and run the command from that directory, using your version.

```sh
shasum -a 256 -c FujiKit-Darkroom-v0.7.1-macos-arm64.dmg.sha256
```

## Local builds and release assets

Run from the repository root with Xcode and Python 3 installed. The default build has no signing credentials and makes no notarization submission.

```sh
Apps/Darkroom/build.sh
open "Apps/Darkroom/.build/FujiKit Darkroom.app"
```

The app, ZIP, DMG and checksum files live in `Apps/Darkroom/.build/`. The build checks for local paths, verifies the packaged code signature and mounts the disk image read-only to check its contents. It detaches the image when finished.

To build versioned ZIP and DMG files plus SHA-256 sidecars, pass a tag matching the app's `CFBundleShortVersionString` and a staging directory. This command builds the app again and does not publish anything.

```sh
Apps/Darkroom/package-release.sh v0.7.1 dist
(cd dist && shasum -a 256 -c *.sha256)
```

## Independent releases

A `v*` tag runs the SDK and CLI tests, publishes the CLI tarball with its checksum and runs the existing Homebrew formula sync for stable versions. The workflow uses generated release notes, so an old `RELEASE.md` cannot advertise an earlier preview. For an SDK and CLI update alone, leave the Darkroom version unchanged.

To include Darkroom, set `CFBundleShortVersionString` in `Apps/Darkroom/Info.plist` to the exact tag version without the leading `v` and increment `CFBundleVersion` before tagging. After the core job succeeds, a separate job checks the app version in that tagged checkout. Only a match runs Darkroom tests and packages the app. The job verifies both archives and their checksums, confirms the release for that exact tag is published, adds the ad hoc preview warning and attaches the four app files.

A failed or skipped app job leaves the SDK and CLI release available. If a packaging step fails, inspect the job log and retry the failed job. If an upload was interrupted, review the existing assets first. The workflow refuses to overwrite them. Darkroom's update checker currently inspects only GitHub's latest release, so a newer CLI-only tag may hide a previous app update. Check the release list directly in that case.

## Optional Developer ID and Apple notarization

Use a signing Mac with an existing Developer ID Application certificate and private key. Set `DARKROOM_SIGN_IDENTITY` to the full certificate name. The build then signs the stripped app with the hardened runtime and a secure timestamp and signs the disk image. Signing alone leaves the build labeled as a preview.

**Setting `DARKROOM_NOTARIZE=1` submits the app ZIP and disk image to Apple.** Only use that option for an authorized distribution build. Set `DARKROOM_NOTARY_PROFILE` to an existing notarytool keychain profile name. Do not put credentials in the checkout or command line. See [Apple's notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

The script requires acceptance, staples and validates the app ticket, rebuilds the ZIP, signs and submits the disk image, and validates its ticket and Gatekeeper assessment. A failure stops packaging. Distribute only assets from a successful run and test the downloaded release on a separate Mac before presenting it as ready for general installation.
