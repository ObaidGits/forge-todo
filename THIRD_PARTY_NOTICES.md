# Third-party notices

Machine-readable notice inputs live in `licenses/third_party.json`; the notice
shipped with application assets is `assets/licenses/NOTICE.txt`. Flutter's
runtime license registry remains available to the eventual application shell.

## Bundled font assets

| Asset                                             | Family                    | License                                                | Upstream source                                                                                                                                                   | Shipped license text                                                        |
| ------------------------------------------------- | ------------------------- | ------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------- |
| Material Symbols (deterministic icon subset)      | `MaterialSymbolsOutlined` | Apache-2.0, Copyright Google LLC                       | <https://github.com/google/material-design-icons> at `bdccbf5f1ac3b7da212179250499b9376091e93c` (`variablefont/MaterialSymbolsOutlined[FILL,GRAD,opsz,wght].ttf`) | `assets/fonts/material_symbols/OFL-Apache-2.0.txt` (verbatim upstream text) |
| Oswald variable font (display/heading roles only) | `Oswald`                  | SIL OFL 1.1, Copyright 2016 The Oswald Project Authors | <https://github.com/google/fonts/tree/main/ofl/oswald> (`Oswald[wght].ttf`)                                                                                       | `assets/fonts/oswald/OFL.txt`                                               |

The Material Symbols binary that ships is
`assets/fonts/material_symbols/MaterialSymbolsOutlined.ttf` (48,884 bytes): a
20-glyph subset of the 8,521,092-byte upstream variable font, produced
reproducibly by `tool/material_symbols/build_subset.py` and pinned by SHA-256 in
`assets/fonts/material_symbols/manifest.json`. Only the glyphs listed there are
redistributed.

Oswald is applied to the display, headline, `titleLarge`, and hero-metric roles
only (`lib/core/ui/forge_typography.dart`); body, label, and UI-chrome text
keeps the platform system font, so no reading typeface is redistributed.

Dependencies must satisfy `licenses/policy.json`. Release automation must
regenerate artifact-specific notices and an SBOM from `pubspec.lock` and native
manifests; this source input is not a substitute for that release gate.
