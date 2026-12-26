# FujiKit Darkroom for Mac

Compare several JPEGs made by the same camera from one RAF. Pick your favorites in sequence and export a story, a post or a PDF of facing pages. You can also review existing JPEG and PNG files from any camera.

## Get the app

[Download the Mac preview](https://github.com/maam00/fujikit/releases/latest). The Darkroom ZIP targets Apple silicon and macOS 15 or later. The preview is ad hoc signed, without Developer ID notarization. macOS may block the download. To build a local copy instead, use a checkout of this repository and Xcode 16 or newer.

```sh
Apps/Darkroom/build.sh
open "Apps/Darkroom/.build/FujiKit Darkroom.app"
```

## Try it without a camera

1. Click **Review existing photos** and select JPEGs or PNGs. Add more with **Add photos**.
2. **Hide names** shuffles the frames and hides their labels. Click a picture to enlarge it. Click again to compare.
3. Pick photos in the order you want to publish them. Click a numbered pick again to remove it. **Clear session** only clears the window.
4. Choose an export format and a destination. Each export creates a fresh folder.

| Format | Output |
| --- | --- |
| Story · Matte | 1080 × 1920 JPEG, full composition on charcoal |
| Story · Fill | 1080 × 1920 JPEG, center crop to fill |
| Post · 4×5 | 1080 × 1350 JPEG, full composition on paper white |
| Magazine · PDF | Two photos per landscape spread in pick order. An unpaired last frame gets a spread to itself. |

The Mac handles resizing, layout, cropping and color management for these exports. They are new files without copied source EXIF or GPS tags. The originals and camera-returned JPEGs remain untouched. For faithful full-resolution camera output, use the JPEG in the render folder.

## Render with an X100VI

**Hardware preview.** The Mac interface has been tested with a simulated camera. It uses the same RAW conversion engine as `fuji rawconv`. This release does not qualify any new camera or firmware.

1. Charge your X100VI. Close any other camera software. Set **Connection Mode → USB RAW CONV./BACKUP RESTORE**. Connect only that body by USB data cable.
2. Choose **Open RAF** and a local RAF from that model. The app checks the file header and requires the camera to report X100VI and USB mode 6.
3. Choose the original profile, Acros + R, Soft Chrome or Reala Ace. Or use **Use recipe JSON** for a [Recipe Exchange v1](../../docs/RECIPE-EXCHANGE.md) file with up to seven looks.
4. Confirm a destination you control. The app transfers the RAF once over USB and asks the camera to render each selected look. Leave the camera connected and awake. No custom C1–C7 slot changes are requested.
5. Check the info button for applied settings and limitations. For example, a recipe cannot recover dynamic range the original RAF did not capture. The original-profile option is a fresh conversion and may differ from the JPEG saved at capture.

Each run saves returned JPEGs and a local `renders.json` in a new folder. The app saves and reads back each JPEG before requesting cleanup of the temporary camera object. If the camera stops responding, keep the output folder and inspect completed frames before trying again. The app cannot recover an interrupted in-camera operation. Check the folder if the window reports an error.

**Privacy.** Camera JPEGs can contain identifying metadata. The local manifest includes a source filename, camera details, requested settings and timing. Keep these private. Choose a folder outside cloud sync if needed. Darkroom has no upload or publishing feature.

## Development

```sh
swift test --package-path Apps/Darkroom
```

The tests use synthetic images and a simulated USB transport. They cover a single RAF upload, multiple looks, refusal of the wrong model, malformed images, a save collision, recipe import, layout dimensions and export order.
