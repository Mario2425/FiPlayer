# Third-Party Notices

## libebur128 1.2.6

FiPlayer vendors libebur128 for EBU R 128 / ITU-R BS.1770 loudness, loudness
range, and true-peak measurement.

- Project: <https://github.com/jiixyj/libebur128>
- License: MIT
- Vendored source: `FiPlayerXcode/FiPlayer/Vendor/libebur128`

The complete upstream license text is included at
`FiPlayerXcode/FiPlayer/Vendor/libebur128/LICENSE.txt`.

## Xiph Opus and Ogg

FiPlayer uses the Opus packet decoder through the
[Opus XCFramework 0.3.0](https://github.com/sbooth/opus-binary-xcframework/tree/0.3.0),
which links to the
[Ogg XCFramework 0.1.3](https://github.com/sbooth/ogg-binary-xcframework/tree/0.1.3).
Xcode pins both packages in `Package.resolved`.

Upstream license notices:
[Opus](https://github.com/xiph/opus/blob/main/COPYING),
[Opusfile](https://github.com/xiph/opusfile/blob/master/COPYING),
[libopusenc](https://github.com/xiph/libopusenc/blob/master/COPYING), and
[Ogg](https://github.com/xiph/ogg/blob/master/COPYING).
