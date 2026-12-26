# FiPlayer Release Roadmap

This roadmap keeps each audio-risky change isolated so a working fallback is
always available.

## 0.1 — Reliable PCM Player

Target formats:

- WAV
- AIFF and AIFC
- FLAC
- M4A containing AAC or ALAC
- MP3
- AAC

Required before release:

- Reliable gapless queue transitions
- Preferred-DAC persistence and disconnect fallback
- Automatic sample-rate matching and honest Exclusive Mode status
- Validate media keys and Now Playing integration across supported macOS versions
- Sleep/wake and output-device hot-plug recovery
- Test fixtures covering every advertised format

The PCM source/output separation, persistent Audio preferences, multi-file
queue, automatic advancement, and draggable playback timeline are already in
place. Adjacent tracks with identical processing formats are pre-opened and
scheduled continuously for gapless playback; format changes deliberately take
the device-reconfiguration path and still need broad hardware validation. The
system media-command center now owns Play/Pause, Previous, Next, Stop, and
timeline seeking while FiPlayer has an active track.

The offline analysis slice provides cancellable, chunked PCM scanning for
combined and per-channel RMS, sample peak, crest factor, DC offset, and
clipped-sample counts, plus plain-text log export. It now includes streaming
TT/DR14-style DR scoring from three-second blocks. Deterministic fixtures check
both level measurements and known DR12/DR6 constructions. Analytic reference
vectors additionally lock the TT block-sizing quirks, exact-multiple remainder,
loudest-block selection, second-highest peak, stereo aggregation, and rounding.
Batch analysis now adds album DR, min/max track DR, duration, sortable results, mixed-rate
diagnostics, explicit failures, and album-aware reports. Comparison against a
reference corpus remains required before claiming exact third-party parity.
The same scan now normalizes common and format-specific metadata, exposes
stream-derived coding properties separately, and reports encoder information
only when the source file actually carries the tag. The scan also calculates
integrated LUFS, loudness range, relative gate, and
overall and per-channel true peak using the vendored libebur128 1.2.6 engine.
Those professional measurements are kept in Technical Details and technical
exports while the standard result remains DR/RMS focused.
Completed scans are now retained in a bounded, versioned Analysis History.
Users can reopen full results for inspection or export and delete one session
or clear the archive without affecting source audio files.

## 0.1.x — Stabilization

Only fixes, diagnostics, accessibility, and hardware compatibility changes.
No new codecs.

## Internet Radio — Staged Utility

- URL validation, bounded M3U/PLS resolution, HLS recognition, HTTP/ICY header
  inspection, and macOS entry points implemented
- Direct Icecast/Shoutcast MP3, AAC, and HE-AAC decoding into the existing DSP
  graph implemented
- Native and Ogg-contained direct FLAC decoding into the existing DSP graph
  implemented
- Bounded buffering, cancellation, pause, and stop implemented
- Live station/title metadata, codec/rate/bitrate reporting, LIVE identity, and
  macOS Now Playing updates implemented
- Network-stall and decoder-startup detection, bounded automatic reconnect,
  cancellation, and manual retry implemented
- Untouched MP3/AAC/FLAC original-stream recording with packet-safe boundaries,
  segmented FLAC reconnects, atomic finalization, and a technical JSON sidecar
  implemented
- Unencrypted HLS master/media transport, live-edge scheduling, byte ranges,
  MPEG-TS/fMP4 decoding, discontinuities, and timed-ID3 metadata implemented
- Clean pre-DSP FLAC/WAV/ALAC/AAC conversion with source-aware recommendation,
  atomic finalization, and a technical JSON sidecar implemented
- Post-preamp/EQ FLAC/WAV/ALAC/AAC recording with a bounded render-thread
  bridge, clipping diagnostics, and timestamped DSP settings implemented
- Original unencrypted HLS archives with untouched media and initialization
  bytes, local playlists, and reconnect part boundaries implemented
- Encrypted HLS remains unsupported

Before calling radio release-ready, run a longer session against authorized
MP3/AAC, FLAC, and HLS streams. Check pause/resume and recovery from a brief
network loss, watch for stale track titles, and reopen the finished recordings.
Check that an HLS archive opens offline with its segment files still alongside
the playlists. Automated fixtures do not cover station-specific behavior.

## 0.2 — Ogg Codecs

- Direct mono and stereo Ogg Opus radio playback implemented
- Ogg Vorbis, local Ogg Opus playback, and original Opus recording remain open
- Header-based codec detection and seeking tests

Both codecs feed the existing PCM output path.

## 0.3 — Verified PCM DSP

- Expand DR and R128 reference-corpus validation
- Verified preamp and live headroom meter implemented
- Parametric graph EQ implemented with magnitude and phase plots
- Filter stability and real-time response tests implemented
- Presets, A/B comparison, undo, and import/export
- External analyzer, clipping, and hardware validation

## 0.4 — DSD-to-PCM

- DSF first
- Uncompressed DFF second
- Automatic high-quality PCM conversion for built-in Mac audio and PCM DACs
- Active DSD preferences with conversion rate, filter, and headroom controls

## 0.5 — DoP 1.1

- Direct Core Audio output backend
- DAC capability probing
- Bit-perfect DoP framing with DSP and software volume bypassed
- Automatic fallback to DSD-to-PCM

## 0.6 — SACD Images

- Content-validated SACD ISO recognition
- Virtual album and track enumeration
- Stereo-area playback
- DST decompression
- Seeking and gapless track transitions

## 0.7 — Advanced DSD

- Driver-exposed native DSD where it can be verified
- Multichannel DSD and SACD areas
- Per-device remembered DSD output mode

Each minor release gets a beta and at least one stabilization pass before the
next audio capability is introduced.
