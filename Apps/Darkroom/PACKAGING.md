# Installing and packaging FujiKit Darkroom

## Install on an Apple silicon Mac

Use macOS 15 or later. Download the **Darkroom DMG** for the desired [release](https://github.com/maam00/fujikit/releases). The ZIP contains the same app. The separate `fuji` tarball is for terminal users.

1. Double-click the DMG and drag **FujiKit Darkroom** onto **Applications** in the disk image.
2. Eject the disk image. Launch **FujiKit Darkroom** from Applications.
3. Try a local folder of JPEGs before connecting a camera. See the [shoot guide](README.md) for the available workflows.

**Preview builds** use an ad hoc signature unless the release explicitly states otherwise. macOS may block an unnotarized download. Leave your security settings in place. If blocked, build from a reviewed checkout using Xcode 16 or later, or wait for a notarized release. A matching SHA-256 verifies that a file matches its published checksum. It does not authenticate the developer.

To check a download, put its matching `.sha256` file beside it and run the command from that directory, using your version.

```sh
shasum -a 256 -c FujiKit-Darkroom-v0.7.0-macos-arm64.dmg.sha256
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
Apps/Darkroom/package-release.sh v0.7.0 dist
(cd dist && shasum -a 256 -c *.sha256)
```

The tag workflow builds the CLI tarball separately. It uses ad hoc signing on the hosted Mac. Review the signing status in the release notes before publication.

## Optional Developer ID and Apple notarization

Use a signing Mac with an existing Developer ID Application certificate and private key. Set `DARKROOM_SIGN_IDENTITY` to the full certificate name. The build then signs the stripped app with the hardened runtime and a secure timestamp and signs the disk image. Signing alone leaves the build labeled as a preview.

**Setting `DARKROOM_NOTARIZE=1` submits the app ZIP and disk image to Apple.** Only use that option for an authorized distribution build. Set `DARKROOM_NOTARY_PROFILE` to an existing notarytool keychain profile name. Do not put credentials in the checkout or command line. See [Apple's notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

The script requires acceptance, staples and validates the app ticket, rebuilds the ZIP, signs and submits the disk image, and validates its ticket and Gatekeeper assessment. A failure stops packaging. Distribute only assets from a successful run and test the downloaded release on a separate Mac before presenting it as ready for general installation.
