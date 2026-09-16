# Vendored binaries

## SvtAv1Enc.xcframework — SVT-AV1

The AV1 encoder. `Sami/Services/SVTAV1Encoder.swift` is its only caller.

| | |
|---|---|
| Upstream | <https://gitlab.com/AOMediaCodec/SVT-AV1> |
| Tag | `v4.2.0` |
| Commit | `9292ec8e32bce26f781f277ec8739b53426c4300` |
| Built | 2026-09-16, Xcode toolchain, `scripts/build-svtav1.sh` |
| Slices | `macos-arm64`, `ios-arm64`, `ios-arm64-simulator` — static, encoder only |
| Size | ~4.6 MB per slice |
| Licence | **BSD-3-Clause-Clear**, plus the **Alliance for Open Media Patent License 1.0** |

### Why it is here

No Apple device encodes AV1 in hardware — VideoToolbox lists no AV1 encoder on
any platform — so AV1 output needs a software encoder inside the app. Before
this, Sami ran a Homebrew `SvtAv1EncApp` through `/usr/bin/env`: absent on every
customer's Mac, not executable from the sandbox if it were present, and
unconditionally an error on iOS. AV1 was hidden in the interface for that
reason.

### Licence obligations

- **BSD-3-Clause-Clear** requires the copyright notice, conditions and
  disclaimer to be reproduced with binary redistributions. The full text ships
  inside the app as `Sami/Licenses/SVT-AV1.txt` (a bundle resource). If the app
  ever gains an acknowledgements screen, SVT-AV1 belongs on it.
- The Clear variant **grants no patent rights** itself. Those come from the
  **AOMedia Patent License 1.0** (`PATENTS.md` in the xcframework, and in the
  bundled text): a royalty-free licence to the AV1 patents of AOMedia members,
  which **terminates for anyone who sues a licensor over AV1 patents**. That
  defensive clause is the one condition worth knowing about for a paid app; it
  asks nothing of an app that does not litigate.
- Both are permissive and compatible with App Store distribution.

### Rebuilding

```sh
scripts/build-svtav1.sh                 # the pinned tag
SVT_TAG=v4.3.0 scripts/build-svtav1.sh  # another release
```

Needs `cmake` and `ninja`. The script clones the tag, builds the encoder library
three times (SVE/SVE2 off — no Apple chip has them; NEON, dot-product and I8MM
on, selected at run time; logging compiled out), and replaces this xcframework
with a module map so Swift can `import SvtAv1Enc`. Update the table above, then
run the `AV1 encoding` test suite: it encodes and **decodes** real clips, which
is the only check that means anything for a bitstream.

### Why a binary, when Lathe vendors libwebp as source

SVT-AV1 is ~340 C files arranged per instruction set and configured by CMake;
SwiftPM cannot express per-architecture sources, so a source vendoring would
have to drop every SIMD kernel and run several times slower. The natural long-
term home is Lathe, beside its other codecs; it lives in Sami for now because
that is where it is used and Lathe's release is a separate process.
