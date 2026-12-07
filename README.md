# FiPlayer
<<<<<<< Updated upstream
A lightweight audio player and analyzer tool built for macOS.

Supported formats:
- .mp3
- .wav
- .aiff
- .flac
- .dsf
- .dff (dsdiff)
- .ogg
- .opus
- .aac
- .alac
- .iso

Runs on CoreAudio, supports exclussive mode for a seamless playback experience.

Please use an external DAC/amp for the best experience*

=======

FiPlayer is a native macOS audio player built for high fidelity playback,
professional control, and a calm, purpose-built listening experience.

## Product Direction

FiPlayer should feel like a serious hi-fi component on the Mac: precise,
reliable, and beautiful without becoming decorative or bloated.

Core priorities:

- High fidelity local audio playback
- Professional graph EQ with no artificial band limit
- Exclusive output control for serious DAC and device workflows
- Clear playback state: file format, sample rate, bit depth, channel count,
  output device, and DSP status
- Native macOS behavior: media keys, menu bar integration, keyboard control,
  drag-and-drop files, and a compact mini player

## First Milestones

1. Native macOS playback prototype
   - Open and play a local audio file.
   - Show basic transport controls.
   - Display current format metadata.

2. Output device control
   - List Core Audio output devices.
   - Route playback to a selected device.
   - Show active sample rate and channel layout.

3. Exclusive Mode foundation
   - Add a user-facing Exclusive Mode toggle.
   - Implement device-focused playback behavior using Core Audio device
     selection, sample-rate control, and hog-mode style locking where
     supported.
   - Provide clear fallback messaging when a device cannot be locked.

4. Professional graph EQ foundation
   - Add unlimited user-created EQ bands.
   - Support common filter types: bell, low shelf, high shelf, low pass,
     high pass, and notch.
   - Add visual curve editing plus precise numeric controls for frequency,
     gain, Q, and slope.
   - Add global preamp/headroom control and per-band bypass.

## Technical Direction

Recommended foundation:

- Swift and SwiftUI for the macOS application shell
- Core Audio / AVAudioEngine for playback, routing, and device integration
- A dedicated DSP layer for EQ, analyzer, gain staging, and future processing
- A clear separation between library/queue state, playback engine state,
  device state, and DSP graph state

## Current Prototype Status

Implemented:

- Explicit first-release format policy for WAV, AIFF/AIFC, FLAC, M4A
  (AAC or ALAC), MP3, and AAC
- A PCM source-loader boundary that validates files before decoding
- A dedicated PCM output engine separated from transport coordination
- Local audio file loading and transport state
- Separate source, processing, and hardware output format reporting
- Core Audio output-device discovery with stable device UIDs
- Direct routing of the AVAudioEngine output unit to the selected device
- Device, default-output, sample-rate, stream, and hog-mode listeners
- Sample-rate matching for Exclusive Mode when the device supports it
- Restoration of the device's previous nominal rate when Exclusive Mode ends
- Real hog-mode acquisition with explicit success and fallback status
- Frame-based pause, stop, seek, and device-switch resume foundations
- Persistent Audio preferences for preferred DAC, Exclusive Mode requests, and
  automatic sample-rate matching
- Multi-file queue with drag-and-drop, double-click playback, previous/next,
  automatic advancement, and clear-queue control
- A live elapsed/remaining timeline with precise drag-to-seek behavior
- A native Audio settings window with an honest placeholder for future DSD
  controls
- A dedicated Analysis workspace that scans files off the playback thread
- Combined and per-channel RMS, sample peak, crest factor, DC offset, and
  clipped-sample measurements
- Streaming TT/DR14-style track DR scoring with per-channel audit values
- Analytic TT DR reference vectors covering block, peak, channel, and rounding
  behavior
- Integrated LUFS, loudness range, relative gate, and overall/per-channel true
  peak through a vendored libebur128 1.2.6 engine
- Deterministic R128 vectors for reference level, loudness range, inter-sample
  peak, silence, and streaming consistency
- Album DR summaries with sortable track results, mixed-format diagnostics,
  failed-file reporting, and album-aware text exports
- Common and format-specific metadata inspection for title, artist, album,
  track/disc numbers, genre, year, encoder, bit depth, and coding type
- Cancellable multi-file analysis with drag-and-drop and native file picking
- Foobar-style plain-text analysis log export
- Persistent analysis history with reopen, delete, and clear-all controls
- Active `-24...+12 dB` playback preamp with exact bypass, persistent settings,
  pre/post gain peak metering, live headroom, and overload warning
- Compensated floating-point accumulation for stable long-file measurements
- Unit tests for format policy, source rejection, preference persistence,
  format reporting, playback-state descriptions, and sample-rate capability
  matching, plus a deterministic analyzer test against a known sine wave

Still intentionally incomplete:

- The graph EQ bands are not connected to the audio path
- Gapless queue scheduling and persistent library access
- Security-scoped bookmarks for files and folders across launches
- Reference-corpus validation for exact third-party DR-meter parity
- Expanded R128 reference-corpus validation and DSP response verification
- Media keys, Now Playing integration, mini player, and accessibility polish

The inactive EQ prototype is intentionally hidden from the running app until
its signal processing is connected and verified.

Third-party notices are recorded in
[`docs/THIRD_PARTY_NOTICES.md`](docs/THIRD_PARTY_NOTICES.md).

See [`docs/ROADMAP.md`](docs/ROADMAP.md) for the staged release plan.

## Build

Open `FiPlayerXcode/FiPlayer.xcodeproj` in Xcode, or run:

```sh
make build
make test
```

The Makefile selects `/Applications/Xcode.app/Contents/Developer` explicitly
and produces an unsigned development build, so it also works when
`xcode-select` points at Command Line Tools or no development signing identity
is installed. Run the app from Xcode when signing is required.

## Design Principle

FiPlayer should not chase every music-app feature. It should win by making
serious playback feel controlled, transparent, and satisfying.
>>>>>>> Stashed changes
