# FujiKit Darkroom for Mac

Turn one shoot into a PDF magazine, a 4:5 carousel and a set of Stories. Start with one connected camera or a folder. The automatic first edit runs locally on the Mac, with no account, cloud model or separate installation of Dial In required.

## Get the app

[Download the Mac preview](https://github.com/maam00/fujikit/releases/tag/v0.7.1). The [drag-to-install DMG and ZIP](PACKAGING.md) target Apple silicon and macOS 15 or later. The preview is ad hoc signed, without Developer ID notarization. macOS may block the download. To build a local copy instead, use a checkout of this repository and Xcode 16 or newer.

```sh
Apps/Darkroom/build.sh
open "Apps/Darkroom/.build/FujiKit Darkroom.app"
```

## First edit in one click

Open the app and click **Try a sample shoot**. Darkroom uses the [eight bundled NASA archive JPEGs](Sample/CREDITS.txt). It saves a five-picture magazine, carousel and Stories to a fresh shoot folder and opens the PDF. Use **Show folder** to see all three formats and credits. This is a local layout example with existing photographs. It skips USB and personal selection. Selections may vary with the Mac’s Vision version.

Choose **New shoot** to start again. **Camera guide** works offline with a manually entered model and firmware. The optional identification button requests device information only. A manual lookup or identification does not validate rendering or slot writes. See [camera testing](../../docs/QUALIFICATION-GUIDE.md).

## Make a trip edition

When editing JPEGs from a folder, the picks appear first, followed by the other source files. Keep the source folder available while comparing them. Unpick and pick frames to set their order. **Remake** writes a separate revision. A verified Dial In sequence stays in its reviewed order unless you change the picks yourself.

| Source | Choose | What happens |
| --- | --- | --- |
| X100VI connected in **USB CARD READER** | USB camera → Camera looks → **Develop my shoot** | Copy RAFs, switch modes at the prompt, then let the camera render the picks. |
| X100VI RAFs on disk or an SD card in a separate reader | Photo folder → Camera looks → **Develop my shoot** | Connect one X100VI in **USB RAW CONV./BACKUP RESTORE**. Leave it in that mode. |
| JPEGs on a connected Fujifilm in **USB CARD READER** | USB camera → Existing JPEGs → **Make my edition** | Import and lay out the camera JPEGs without a mode change. |
| JPEGs or PNGs on disk | Photo folder → Existing JPEGs → **Make my edition** | Local automatic selection and layout, no camera required. |
| Reviewed [Dial In](https://github.com/maam00/dialin-tools) sequence | Photo folder → Existing JPEGs → **Make my edition** | Select the complete `photos finish` folder with `results.json`. Verify the SHA-256 of each file and retain the exact sequence of 1–20 pictures and its title. |

### Getting the camera ready

Charge the camera, close Photos and other camera tools, use a USB data cable and connect only the intended body. Allow camera or folder access if macOS prompts. USB import copies up to the newest 100 files of the selected kind on the latest dated still-photo day, based on the catalog dates reported by macOS. For older or larger shoots, use a local photo folder. Folder scans include subfolders, skip hidden files and symlinks, and accept up to 2,000 candidate photos. Choose a folder of originals to avoid selecting thumbnails or earlier edits. Allow several GB of free space for full-resolution RAFs and alternate JPEGs.

**Why the mode change?** The X100VI hides its card during USB RAW conversion. After the import completes, wait for the prompt, unplug the camera, select USB RAW CONV./BACKUP RESTORE and reconnect the same body. The edit continues automatically. The app checks the model and USB mode, without checking the serial number. If it times out, use the saved Imports folder as the source and reconnect in conversion mode.

### What the editor does

- Choose an optional title and 1–20 picks (default 12). Names, timestamps and notes in files never trigger commands.
- For automatic edits Darkroom scores JPEGs, PNGs or the embedded camera previews of X100VI RAFs. It combines Apple's on-device Vision scores with detail and exposure checks, separates similar bursts and spaces picks across moments in the shoot. It uses capture times when available. Similar or unreadable frames can reduce the count. This is a subjective first pass. Check expressions, critical focus and the final sequence yourself.
- Camera looks defaults to four profiles. Choose **Looks** to import a Recipe Exchange file or a Dial In planner `plan.json` and select up to seven looks. Only development fields are used. The app sends each selected RAF once, saves and verifies the returned JPEGs before requesting removal of temporary objects, and stops on unconfirmed cleanup. C1–C7 stay untouched. No simulated color is substituted if camera development fails.
- Darkroom picks one version per photograph for the main edition. With multiple camera looks it also produces an entire edition per profile in the same order. Click **Magazine** to reopen the PDF. Change picks in the grid and click **Remake** to create a separate revision.

### What to share

The default location is `~/Pictures/FujiKit Darkroom`. Every run has a fresh folder. Each completed **Edition** contains **Magazine.pdf**, **Carousel** (1080 × 1350) and **Stories** (1080 × 1920). Social exports fit the full composition on a matte. Check the title and visible photo contents before sharing.

Keep **Imports**, **Renders**, **Picks** and **edit.json** private. These include full-size copies, original metadata or local edit details. A successful run ends with edit.json. If interrupted, inspect saved files before retrying. The app never posts anything. Choose a destination outside cloud sync if desired.

### From Dial In on a Mac

Install this app (v0.6.0 or newer) in Applications. From a [Dial In checkout](https://github.com/maam00/dialin-tools/tree/main/modules/photos), run the following against a photo folder or the complete output of `photos finish`. Use a new destination whose parent exists, outside the input.

```sh
node scripts/dialin.mjs photos edition --input /path/to/shoot --out /path/to/edition --title "Late Light"
```

The command runs the same editor and layouts with zero USB operations. Passing just the Sequence subfolder makes a new automatic edit. Passing the enclosing finished directory preserves the reviewed order. To take a Darkroom selection back into Dial In for a closer review, run `photos prepare` on the private Picks folder.

## Try it without a camera

1. Click **Add photos** and select JPEGs or PNGs. Add more with **Add photos**.
2. **Hide names** shuffles the frames and hides their labels. Click a picture to enlarge it. Click again to compare.
3. Pick photos in the order you want to publish them. Click a numbered pick again to remove it. **New shoot** only clears the window.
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
3. Choose the original profile, Acros + R, Soft Chrome or Reala Ace. Or use **Use plan or recipe JSON** for a [Recipe Exchange v1](../../docs/RECIPE-EXCHANGE.md) file with up to seven looks.
4. Confirm a destination you control. The app transfers the RAF once over USB and asks the camera to render each selected look. Leave the camera connected and awake. No custom C1–C7 slot changes are requested.
5. Check the info button for applied settings and limitations. For example, a recipe cannot recover dynamic range the original RAF did not capture. The original-profile option is a fresh conversion and may differ from the JPEG saved at capture.

Each run saves returned JPEGs and a local `renders.json` in a new folder. The app saves and reads back each JPEG before requesting cleanup of the temporary camera object. If the camera stops responding, keep the output folder and inspect completed frames before trying again. The app cannot recover an interrupted in-camera operation. Check the folder if the window reports an error.

**Privacy.** Camera JPEGs can contain identifying metadata. The local manifest includes a source filename, camera details, requested settings and timing. Keep these private. Choose a folder outside cloud sync if needed. Darkroom has no upload or publishing feature.

## Development

```sh
swift test --package-path Apps/Darkroom
```

The tests use synthetic images and a simulated USB transport. They cover a single RAF upload, multiple looks, refusal of the wrong model, malformed images, a save collision, recipe import, layout dimensions and export order.

## Personal selection and updates

Open **Personal selection** on the welcome screen or in the gear menu. This experiment starts off. To teach it, enable the toggle and either change the picks in a reviewed grid or choose two separate JPEG/PNG folders containing your favorites and the alternatives you actually passed over. Check every unpicked frame before choosing **Learn**. Learning uses all readable unpicked frames in that grid as alternatives. Repeating a lesson adds weight again. You can also use **Add photos** to compare a small set without starting an edit.

Future automatic selections and mixed camera-look choices use a limited adjustment based on light, color, detail and composition. Results can get worse. The CLI, sample and reviewed Dial In sequences ignore the profile. No automatic training takes place. The local profile at `~/Library/Application Support/FujiKit Darkroom/taste-v1.json` contains aggregate numeric preferences, counts and settings. Disabling it preserves the file. **Forget preferences** erases it. Your shoot folders, originals, edit receipts and exported images stay separate.

**Check for updates** in the gear menu requests public release details from GitHub. Automatic checks start off. Opting in allows one check on launch per day. GitHub receives your network address. These requests contain no photographs, model details or preferences. Release links open in your browser. Darkroom never downloads or executes a replacement automatically.
