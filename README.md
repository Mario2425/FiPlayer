# FiPlayer

A native macOS audio player and analysis utility for careful listening,
transparent output control, and trustworthy offline measurements.

[![Platform: macOS 15.3+](https://img.shields.io/badge/macOS-15.3%2B-000000?logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)](https://www.swift.org/)
[![License: MPL-2.0](https://img.shields.io/badge/License-MPL--2.0-2ea44f.svg)](LICENSE)

> [!IMPORTANT]
> FiPlayer is under active development and does not have a stable release yet.
> Build it from source for testing, and expect features and storage formats to
> change before version 1.0.

## Why FiPlayer?

FiPlayer aims to bring the useful parts of a serious desktop audio tool to the
Mac without turning into a large media suite. It combines a focused local music
player with output-device control, live gain monitoring, and
offline audio analysis.

The project has three priorities:

- **Faithful playback:** a clear PCM signal path, explicit DSP state, and honest
  reporting of source, processing, and hardware formats.
- **Useful device control:** direct Core Audio device selection, automatic
  sample-rate matching, and best-effort Exclusive Mode.
- **Understandable analysis:** concise DR and RMS results by default, with LUFS,
  LRA, true peak, channel data, and audit values available when needed.

## What Works Today

### Playback

- Local PCM playback for WAV, AIFF/AIFC, FLAC, M4A containing AAC or ALAC,
  MP3, and AAC
- Multi-file queue with file picker, drag and drop, previous/next, automatic
  advancement, double-click playback, and queue clearing
- Play, pause, stop, and frame-based seeking with elapsed and remaining time
- Gapless scheduling for adjacent tracks with compatible processing formats
- macOS media controls and Now Playing information
- Separate source, processing, and hardware-output format readouts
- Internet-radio URL inspection through `File > Open Stream URL…` (`⌘L`),
  including bounded M3U/PLS resolution, HLS recognition, redirects, and
  reported Icecast/Shoutcast station, codec, bitrate, and sample-rate metadata
- Direct Icecast/Shoutcast MP3, AAC, HE-AAC, native FLAC, and Ogg-contained
  FLAC playback with incremental Core Audio decoding, bounded buffering,
  pause/stop, and system media controls
- Unencrypted HLS live playback with master/media playlists, live-edge startup,
  master-playlist variant selection, MPEG-TS and fragmented-MP4 decoding, byte ranges,
  discontinuities, and timed-ID3 track metadata
- Live ICY station and track metadata with artist/title updates, a restrained
  LIVE identity in the player, and matching macOS Now Playing information
- Stall and disconnect recovery with bounded automatic retries, visible
  connection states, pause/stop cancellation, and immediate manual retry
- Original-stream recording for direct MP3, AAC, and HE-AAC radio: compressed
  audio frames are saved without decoding or re-encoding, ICY metadata blocks
  are excluded, and reconnects resume at a valid frame boundary
- Atomic recording finalization with a neighboring JSON sidecar containing
  source details, reported technical values, track changes, reconnect events,
  and any partial bytes discarded at connection boundaries
- Radio PCM follows the same preamp, parametric EQ, stereo meters, output-device
  routing, and decoded sample-rate matching path as local files

> [!NOTE]
> Encrypted HLS, Ogg Vorbis/Opus, HLS/FLAC original-stream recording, and
> converted/processed recording modes are later radio milestones.

### Output and DSP

- Core Audio output-device discovery and routing by stable device identifier
- Preferred-device persistence and fallback when a device is unavailable
- Automatic nominal sample-rate matching where the selected device permits it
- **Exclusive Mode** that attempts Core Audio hog-mode ownership and reports
  what the hardware and driver actually allowed
- Active preamp from `-24 dB` to `+12 dB`, exact bypass, and persistent settings
- Native parametric graph EQ with magnitude and unwrapped-phase views
- Bell, low/high shelf, low/high pass, band-pass, notch, and tilt
  filters; cut slopes from `6` through `48 dB/oct`
- Persistent user-created bands with per-band and global bypass, numeric editing,
  draggable graph nodes, and real-time changes
- Responsive stereo sample-peak meters with peak hold, clip indicators, and
  live input peak, output peak, and headroom values
- Floating-point processing above 0 dBFS without a hidden limiter, allowing
  overloads to be measured instead of concealed

### Offline Analysis

- Full-track and per-channel RMS, sample peak, crest factor, DC offset, and
  clipped-sample counts
- Streaming TT/DR14-style track DR calculation and album DR summaries
- Integrated LUFS, loudness range (LRA), relative gate, and overall/per-channel
  true peak through the vendored `libebur128` engine
- Compact standard results plus an optional technical view and technical report
- Cancellable batch analysis, sortable results, mixed-format diagnostics, and
  explicit per-file failures
- Plain-text report export
- Metadata inspection for common title, artist, album, numbering, genre, year,
  encoder, codec, sample-rate, bit-depth, and channel fields
- Persistent analysis history for the latest 50 completed sessions, including
  reopen, export, individual deletion, and clear-all controls

For precise definitions and validation boundaries, see
[Audio Analysis](docs/ANALYSIS.md).

## Exclusive Mode on macOS

macOS does not provide one universal exclusive-output switch that behaves the
same way with every built-in device, interface, and DAC. FiPlayer therefore
uses the term **Exclusive Mode** for a transparent group of actions:

1. Route directly to the selected Core Audio output device.
2. Match its nominal sample rate to the current source when supported.
3. Request hog-mode ownership when the driver allows it.
4. Restore the previous device rate when Exclusive Mode ends.

The interface reports the result rather than claiming exclusivity when the
device rejected part of the request. Exclusive Mode is not currently a promise
of bit-perfect output; the active path still uses `AVAudioEngine` and may
perform format conversion when required by the hardware.

## Supported Formats

| Format | Current status |
| --- | --- |
| WAV | Playback and analysis |
| AIFF / AIFC | Playback and analysis |
| FLAC | Playback and analysis |
| M4A (AAC or ALAC) | Playback and analysis |
| MP3 | Playback and analysis |
| AAC | Playback and analysis |
| Ogg Vorbis / Opus | Planned |
| DSF / DFF | Planned |
| SACD ISO | Planned |

Support is validated by the file extension and the decoder capabilities
available through the current PCM source path. DSD playback, DoP, SACD images,
and audio conversion are roadmap work and are not implemented yet.

## Sample Rates

FiPlayer does not restrict PCM playback to a fixed list of sample rates. A
track can be opened when its format and sample rate are supported by the macOS
decoder used by the current PCM source path. The actual hardware rate is then
limited by the selected Core Audio output device and its driver.

The player reports three rates separately:

- **Source:** the sample rate stored in the audio file.
- **Processing:** the rate used by FiPlayer's `AVAudioEngine` graph.
- **Output / Nominal Rate:** the active rate reported by the output device.

With **Exclusive Mode** and **Automatically match the source sample rate**
enabled, FiPlayer requests the source rate from the selected device. The
request succeeds only when the device advertises that rate and allows its
nominal rate to be changed. If it cannot be matched, FiPlayer reports the
failure and Core Audio may perform sample-rate conversion. The previous device
rate is restored when Exclusive Mode ends.

Sample-rate matching alone does not guarantee bit-perfect playback. The active
PCM path currently uses floating-point `AVAudioEngine` processing, and its
format readouts are the authoritative description of the path in use. DSD and
PCM/DSD conversion are not implemented yet.

## Build From Source

### Requirements

- A Mac running macOS 15.3 or later
- Apple silicon for the current Makefile destination
- Xcode 16 or later with the macOS SDK installed
- Command Line Tools (`xcode-select --install`) for terminal builds

Clone the repository and build the unsigned Debug configuration:

```sh
git clone https://github.com/Mario2425/FiPlayer.git
cd FiPlayer
make build
```

To run FiPlayer during development, open
`FiPlayerXcode/FiPlayer.xcodeproj` in Xcode, select the **FiPlayer** scheme, and
press **Run**.

Run the unit and reference-vector tests with:

```sh
make test
```

The Makefile explicitly uses `/Applications/Xcode.app/Contents/Developer`,
writes Derived Data to `/tmp/FiPlayerDerivedData`, and disables code signing.
Override its variables when necessary, for example:

```sh
make build DERIVED_DATA=/tmp/MyFiPlayerBuild CODE_SIGNING_ALLOWED=YES
```

## Architecture at a Glance

```text
SwiftUI app
├── PlaybackEngine         transport, queue, timing, format changes
├── PCMOutputEngine        AVAudioEngine graph and device routing
├── OutputDeviceManager    Core Audio discovery, rate control, hog mode
├── DSPGraph               preamp, graph EQ state, and live metering
└── AnalysisController     chunked offline analysis and result history
```

The active playback path is intentionally small:

```text
player -> preamp -> native parametric EQ bank -> main mixer -> output device
```

The response graph is evaluated from FiPlayer's double-precision biquad model.
Playback uses an in-process `AVAudioUnitEQ` bank, avoiding plug-in discovery,
helper applications, and runtime Audio Component registration.

More detail is available in [Architecture](docs/ARCHITECTURE.md) and the
[DSP Contract](docs/DSP.md).

## Measurement Notes

- The current `DR` value is identified as **TT DR reference v1**. Deterministic
  tests cover the published algorithm's important block, peak, channel, and
  rounding behavior, but real-release corpus validation is still required
  before claiming exact parity with a closed-source meter.
- LUFS, LRA, and true peak use `libebur128 1.2.6` and deterministic EBU/ITU
  reference-style test vectors.
- The live playback meter reports sample peak. Offline true peak is the
  authoritative measurement for inter-sample peaks.
- These measurements are engineering tools, not certification from a standards
  laboratory.

## Privacy and Local Data

FiPlayer analyzes local audio on the Mac; samples are not uploaded or copied
into the history archive. Internet-radio playback connects only to the stream
URL the user opens (including redirects and playlist targets).

Analysis history is stored as versioned JSON at:

```text
~/Library/Application Support/FiPlayer/AnalysisHistory.json
```

The archive contains measurements, metadata, and original file paths. It keeps
the newest 50 completed sessions. Cancelling an analysis does not create a
history entry.

## Roadmap

Near-term work focuses on reliability before adding more formats:

- Hardware testing for hot-plug, sleep/wake, sample-rate changes, and common DACs
- Broader gapless-playback and media-control validation
- Security-scoped bookmarks for persistent file and folder access
- Graph-EQ presets, A/B comparison, undo, and import/export
- Internet-radio capture conversion and processed-output recording modes
- Ogg Vorbis and Opus
- DSD-to-PCM, followed by verified DoP output and SACD image support
- Precise PCM/DSD conversion workflows after the playback paths are proven

See the staged [Release Roadmap](docs/ROADMAP.md) for the planned order and
validation gates.

## Contributing

FiPlayer is early, and focused contributions are welcome. Before opening a pull
request:

1. Keep audio behavior explicit; do not silently limit, resample, or claim
   exclusive/bit-perfect output without reporting the actual path.
2. Add deterministic tests for DSP, metering, format, or measurement changes.
3. Keep audio-render callbacks free of locks, allocation, disk access, and UI
   work.
4. Run `make test` and describe the hardware or fixtures used for manual audio
   validation.
5. Keep unrelated refactors out of feature and bug-fix changes.

Bug reports are most useful when they include the macOS version, Mac model,
audio device or DAC, source format, sample rate, reproduction steps, and the
status shown by FiPlayer. Use
[GitHub Issues](https://github.com/Mario2425/FiPlayer/issues) to report a problem
or discuss a focused enhancement.

## License and Credits

FiPlayer is available under the [Mozilla Public License 2.0](LICENSE).

Loudness, LRA, and true-peak analysis use the vendored
[`libebur128`](https://github.com/jiixyj/libebur128) project, also under the MIT
License. See [Third-Party Notices](docs/THIRD_PARTY_NOTICES.md) for details.
