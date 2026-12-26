# Third-Party Notices

FujiKit's original code and protocol documentation are licensed under [MIT](LICENSE). Upstream open-source work that informed or contributed to this implementation retains its original MIT notices below:

| Project | Material referenced or adapted | License |
| --- | --- | --- |
| [kostanye/fujikit](https://github.com/kostanye/fujikit/tree/d16c8a081722bcfc83a233f7d3c8681ff78f3d7b) | Batch RAW development, tether protocol and simulated camera tests, GFX100S community record and USB reliability research | [MIT](third_party/licenses/kostanye-fujikit.txt) |
| [FilmKit](https://github.com/eggricesoy/filmkit) by eggricesoy | PTP property, custom-slot, and in-camera RAW conversion encodings (`SlotEncoder`, `PresetValues`, `RawConv`) | [MIT](third_party/licenses/FilmKit.txt) |
| [fuji-bridge](https://github.com/Th0rgal/fuji-bridge) by Thomas Marchand | USB/Bluetooth transport patterns, Wi-Fi PTP/IP gallery import, and secure BLE findings | [MIT](third_party/licenses/fuji-bridge.txt) |
| [libfuji](https://github.com/petabyt/libfuji) by Daniel Cook | PTP/IP handshake, gallery session properties, and Bluetooth/settings-file protocol references | [MIT](third_party/licenses/libfuji.txt) |
| [furble](https://github.com/gkoh/furble) by Guo-Rong Koh | Bluetooth LE pairing and characteristic protocol references | [MIT](third_party/licenses/furble.txt) |
| [fffw](https://github.com/tiredboffin/fffw) by tiredboffin | GATT characteristic tables and protocol references (no camera firmware is distributed) | [MIT](third_party/licenses/fffw.txt) |
| [helios](https://github.com/KyleOndy/dotfiles/tree/main/nix/pkgs/helios) by Kyle Ondy | `FUJIFILMX-BACKUP` settings-file layout and checksum references | [MIT](third_party/licenses/helios.txt) |

Full license texts are preserved in [`third_party/licenses/`](third_party/licenses/), with pinned upstream revisions in [`third_party/license-sources.json`](third_party/license-sources.json).

Some Bluetooth characteristic identifiers, constants, and message sequences were identified through interoperability study. No FUJIFILM source code, firmware, binaries, or proprietary assets are included.

FujiKit is an independent open-source project and is not affiliated with or endorsed by FUJIFILM Corporation.
