# FujiKit Recipe Exchange v1

Use the [JSON Schema (Draft 2020-12)](../conformance/recipe-v1/schema.json) and
[synthetic test vectors](../conformance/recipe-v1/vectors.json) to exchange recipes across
Swift, Rust, TypeScript or other clients. The version belongs to the schema and the
caller’s format selection. The original JSON payload stays unchanged. Do not add a
version key or wrap it in an envelope. A new required field, enum spelling or unit
requires a new schema version.

## Check a file offline

```sh
fuji recipe-check examples/recipes/classic-chrome-day.json --json
fuji recipe-check examples/recipes/street-chrome.json --model X100VI --firmware 1.32
```

The first example checks all three looks. The second additionally checks the model’s
slot constraints and the model/firmware USB qualification record. Try the second with
X100V and firmware 3.01 to see a refusal for the half-step highlight. A model alone
checks model constraints without assuming firmware. Firmware requires a model.

Successful validation exits 0. Invalid input or incompatible hardware exits 1.
`--json` reports the version, document kind, look count, optional target and notices
on success, or an error for a rejected document. The command reads a file locally.
It neither contacts a camera nor grants write permission. For a slot-by-slot review
use `fuji project` on individual looks and inspect the destination backup.

## Document shapes and units

| Kind | Shape | Details |
| --- | --- | --- |
| `recipe` | One [flat look](../examples/recipes/street-chrome.json) | Snake-case keys and case-sensitive enum names |
| `list` | An [ordered array](../examples/recipes/classic-chrome-day.json) | One to seven looks |
| `day_plan` | Object with `summary` and `looks` | Each flat look adds `when`, `exposure` and `tip` |
| `moment_plan` | Object with `scene`, `looks`, `exposure`, `focus_tip` and `why` | Plain looks plus shared context |

* Use UTF-8 without a BOM and at most 1,048,576 bytes including whitespace. Reject
  duplicate keys at every depth before a dictionary parser can erase them. Reject
  trailing commas, unknown keys and nulls. All lists contain one to seven looks.
* Write numbers in plain decimal notation without exponents. Emit integer tokens for
  integer fields for compatibility with strict Rust decoders. Highlight and shadow use
  displayed values from −2 to +4 in half steps. A port storing doubled integer units
  maps −0.5 to −1 internally and exports −0.5. Use the schema for all ranges.
* Include `kelvin` on every look. With Kelvin white balance, use 2500–10000 in tens.
  Otherwise use 0 or preserve an existing valid temperature as inactive metadata.
  Never activate it implicitly. Preserve color-only fields on monochrome recipes too.
* Preserve full Unicode names, dial suggestions, notes and array order. An absent
  look-level `why` differs from an empty string. Moment-level `why` is required.
  Slot names can change during projection. Names, omitted color settings and inactive
  temperatures can trigger notices. Tips and exposure suggestions stay in the file.

## Swift

```swift
import Foundation
import FujiKit

func validateAndExport(_ data: Data) throws -> Data {
    let checked = try RecipeExchange.decode(data)
    print(checked.document.kind.rawValue, checked.document.recipes.count)
    return try checked.encoded()
}

let bytes = try RecipeExchange.encode(.recipe(Recipe(name: "Dawn", filmSim: .astia)))
let checked = try RecipeExchange.decode(bytes, model: "X100VI", firmware: "1.32")
```

Use the full `document` for editing. Exporting only `document.recipes` discards plan
context. `encoded()` preserves missing notes through `omittedWhy` (zero-based indices).
When editing, pass `omittingWhy:` to `RecipeExchange.encode` only for still-empty notes,
remapping indices if you reordered looks. Equality is semantic. Spacing, object key
order, escape spelling and numeric formatting can change.

## Migration and port checks

Existing `Recipe` decoding and CLI loaders retain their behavior. For older inputs,
supply missing inactive `kelvin` as 0 after review. Keep unknown fields in the original
file and explicitly resolve unsupported settings. Split longer arrays deliberately.
Extract a legacy `plan.looks` wrapper only after accounting for its other metadata.
A plain `looks` wrapper, a backup and a partial edit are outside v1.

The four shapes match the [OpenFugaku Rust adapter’s document types](https://github.com/openfugaku/openfugaku-tools/blob/3228c65e9a5189e015dd00ecb8f52f3fed2e1adc/crates/fuji-ptp/src/fujikit.rs).
That revision permits arbitrary inactive Kelvin values and some temperatures outside
the Swift step rule. V1 applies [FujiKit’s numeric validation](../Sources/FujiKit/Recipe.swift)
and its own list bounds. Run conformance tests before claiming compatibility.

For each vector, validate `document` directly or feed the exact UTF-8 content of
`raw` to your parser. Match `valid`, and on success check `kind` and semantic
round-trip equality. Where present, `compatible` is a separate FujiKit slot check
against the specified model and firmware. A schema validator alone cannot check raw
syntax, input size or camera restrictions. Run the Swift reference suite with
`swift test --filter RecipeExchangeTests`.
