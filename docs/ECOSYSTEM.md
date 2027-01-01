# Projects building on FujiKit

Public evidence checked on 1 January 2027. Follow the source links to see what each project uses. The links document implementations, releases and credits. We have no installation counts or independent hardware results for the apps themselves.

## Swift clients

[Client build results and migration examples](UPGRADING.md#client-builds-against-090) cover the Cassini and Koma snapshots we compiled locally with FujiKit 0.9.0.

| Project | What to look at | Start here in FujiKit |
| --- | --- | --- |
| [Koma](https://github.com/danielzmeow/Koma) | [iPhone and Mac targets](https://github.com/danielzmeow/Koma/blob/75af34e0048333d6b9bdbcefb7cf7e347ca61e47/Koma.xcodeproj/project.pbxproj#L191-L252), [photo transfer](https://github.com/danielzmeow/Koma/blob/75af34e0048333d6b9bdbcefb7cf7e347ca61e47/Koma/Services/FujiKit/PhotoTransferService.swift), [custom slots and on-camera development](https://github.com/danielzmeow/Koma/blob/v1.0.0/Koma/Services/FujiKit/CameraStudioService.swift#L561-L579). [Mac release](https://github.com/danielzmeow/Koma/releases/tag/v1.0.0); uses FujiKit 0.9.1 and contributed an [iOS sandbox import fix](https://github.com/maam00/fujikit/pull/45). Koma credits Koko for geotagging. | [Share a USB session](SHARED-SESSION.md) · [Recover an import](../examples/WirelessStarter/) |
| [Cassini](https://github.com/charlesbeaumont/cassini) | [Mac release 0.4.0](https://github.com/charlesbeaumont/cassini/releases/tag/v0.4.0) (updated from [0.3.0](https://github.com/charlesbeaumont/cassini/releases/tag/v0.3.0)) for developing X100VI RAW files with the camera’s processor. See its [camera engine](https://github.com/charlesbeaumont/cassini/blob/v0.3.0/Sources/Cassini/Engine/CameraEngine.swift#L55-L87) and [recipe adapter](https://github.com/charlesbeaumont/cassini/blob/v0.3.0/Sources/Cassini/Model/CameraRecipe.swift#L1-L14). | [Export a saved look](UPGRADING.md#exporting-a-saved-look) · [Recipe archives](RECIPE-ARCHIVE.md) |
| [Fujui](https://github.com/gkarolyi/fujui/tree/a3847e05a930c19f79ba1856f4f96ffaff0686b4) | SwiftUI editor using a [simulated camera](https://github.com/gkarolyi/fujui/blob/a3847e05a930c19f79ba1856f4f96ffaff0686b4/README.md#L34-L37). This snapshot demonstrates a mock workflow only. | [Change and restore a simulated slot](../examples/SDKStarter/) |

If you already ship a Swift client, check [upgrading an existing app](UPGRADING.md) before updating your package pin.

## Other languages and transports

These projects implement portions of the protocol or file format independently. Check the linked revision for the exact scope. None of the links implies conformance with the latest suite.

| Project | Implementation | Test your implementation |
| --- | --- | --- |
| [FilmKit Studio fork](https://github.com/stefanovazzocell/filmkit) | [TypeScript port of the 0.2.2 USB qualification flow](https://github.com/stefanovazzocell/filmkit/blob/8426c92dbc25104423f55f41abb53109a3b23f87/src/ptp/usb-qualify.ts#L1-L16). Its author [reported an X-T5 4.32 run over WebUSB on Linux](https://github.com/maam00/fujikit/issues/6#issuecomment-7334898194). Native verification is [still open](https://github.com/maam00/fujikit/issues/31). | [Compare slot selection, readback, restore and restart traces](../conformance/) |
| [OpenFugaku / FujiMod](https://github.com/openfugaku/openfugaku-tools) | [Rust reader and writer for FujiKit recipe JSON](https://github.com/openfugaku/openfugaku-tools/blob/cba84f101c3dd0c348c18b0ba57ab13a479965c6/crates/fuji-ptp/src/fujikit.rs#L1-L20) and [cross-platform camera SDK](https://github.com/openfugaku/openfugaku-tools/issues/1349). | [v1 tests](../conformance/recipe-v1/) · [Rust archive adapter](../conformance/recipe-archive-v2/rust/) |
| [Darkgrade](https://github.com/darkgrade/darkgrade) | [TypeScript Bluetooth and Wi-Fi connection sequence](https://github.com/darkgrade/darkgrade/commit/62b79ce0cd0be03925d6f358adcb16c1254b06cf) and [X100VI Wi-Fi driver](https://github.com/darkgrade/darkgrade/issues/180) based on FujiKit’s wireless flows. | [Trace Bluetooth and Wi-Fi operations in the protocol guide](FUJIFILM-PROTOCOL.md) |
| [Fujifilm Express](https://github.com/fujifilm-express/fujifilm-express-app) | JavaScript desktop and mobile-browser manager ([v0.97.0](https://github.com/fujifilm-express/fujifilm-express-app/releases/tag/v0.97.0)) implementing [USB C1–C7 recipe writes and in-camera RAW conversion](https://github.com/fujifilm-express/fujifilm-express-app/blob/main/README.md#L66-L68) (tested on X-T4 fw 2.12) from FujiKit’s protocol notes. | [Compare slot selection, readback, restore and restart traces](../conformance/) |

## Forks and command-line integrations

- [kostanye/fujikit](https://github.com/kostanye/fujikit) explores [GFX100S](https://github.com/kostanye/fujikit/commit/143fee0b2da), [tethered capture](https://github.com/kostanye/fujikit/pull/2) and [batch RAW development](https://github.com/kostanye/fujikit/pull/4). FujiKit 0.8 adapts the [batch workflow](BATCH-RAW.md) and a [simulated capture sequence](TETHER.md) with read-only USB inspection. Live shutter release, exposure overrides and camera-side aspect overrides remain outside this release. The [GFX100S 2.13 report](../records/community/GFX100S-2.13.json) is community evidence. Check [upstream compatibility](COMPATIBILITY.md) separately.
- [Wanngo’s X100V recipe gallery](https://github.com/quango2304/wanngo_web/blob/55a70373f0be73976ca043256cbfc3cdbb7f198d/sites/ffrecipe/public/app.js) generates prompts and commands targeting a fork. Command generation alone does not demonstrate a successful camera write.

## Credits, references and proposals

[FujiTone](https://github.com/AbdulDavids/fujitone-site/blob/main/src/components/site.tsx#L58-L61) credits FujiKit and its developer contributed an [iOS lifecycle fix](https://github.com/maam00/fujikit/pull/27) and [X-T4 evidence](https://github.com/maam00/fujikit/pull/28). The public link is a product page. We could not inspect the app’s source.

**[Fujilink](https://github.com/cedarcreeks/Fujilink)** ([0.3.0](https://github.com/cedarcreeks/Fujilink/releases/tag/0.3.0), MIT, distinct from `clearmingxi/FujiLink`) — zero-dependency Swift Mac app that copies photos over the camera’s own Wi-Fi, by cable or from the card, read-only by design. Written from FujiKit’s protocol notes (gallery, greeting order and Bluetooth pairing), credited in [NOTICE.md](https://github.com/cedarcreeks/Fujilink/blob/main/NOTICE.md#L11); no SDK dependency. Hardware tested on X-T30 II only (Bluetooth pairing simulated).

[FujiLink](https://github.com/clearmingxi/FujiLink/blob/main/README.md#L89), [Recipe Loader](https://github.com/sahanKurt/recipe-loader/blob/main/README.md#L71), [Fuji-transfer](https://github.com/gligorliviu1-source/Fuji-transfer/blob/main/THIRD_PARTY_NOTICES.md#L8), [Shutterline](https://github.com/ReVaas/shutterline/blob/main/docs/CREDITS.md#L11) ([v0.8.44](https://github.com/ReVaas/shutterline/releases/tag/v0.8.44), USB recipe reading), [Fuji AI Assistant](https://github.com/ai-camera-assistant/fuji-ai-assistant/blob/main/NOTICE.md), [Sunpier](https://github.com/sunpier-app/sunpier/blob/main/README.md#L92) ([v1.0.2](https://github.com/sunpier-app/sunpier/releases/tag/v1.0.2), iOS multi-brand Wi-Fi transfer), [Fuji Desktop](https://github.com/BugKillR/fuji-desktop/blob/main/README.md#L177) ([v0.4.12](https://github.com/BugKillR/fuji-desktop/releases/tag/v0.4.12), Windows USB/Wi-Fi browser and importer) and [fujifilm-ptp-reference](https://github.com/zgrimz/fujifilm-ptp-reference/blob/main/README.md#L62) ([credits](https://github.com/zgrimz/fujifilm-ptp-reference/blob/main/README.md#L140), cross-checked PTP, settings-file and Bluetooth backup documentation from *Fuji Cookbook*) cite FujiKit research. A protocol credit alone doesn’t demonstrate an SDK dependency.

Open design discussions and proposals include [X-H2 support in Photowalker](https://github.com/radiosilence/photowalker/issues/13), [USB in Fuji AI Assistant](https://github.com/ai-camera-assistant/fuji-ai-assistant/issues/8), [a Dart USB implementation for Linux](https://github.com/Kianosh-Solheim/fuji-recipes/pull/1) and [USB in-camera RAW conversion and C1–C7 presets in FilmSimulationStudio](https://github.com/YoungFaithful/FilmSimulationStudio/issues/1). These links record requests and experiments.

## Add a project or report a gap

Send a PR against this file with a public source link, the exact feature you use and the tested SDK version or revision. For a private app, a public credit or technical note is enough for the credits section. To [report an integration problem](https://github.com/maam00/fujikit/issues/new?template=integration.yml), share the smallest synthetic example that reproduces it. Keep camera backups, private photo data, device identifiers and network details out of public reports.
