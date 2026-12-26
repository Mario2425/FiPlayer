# FiPlayer Architecture

## Goal

Build a native macOS audio player centered on high fidelity playback,
professional DSP control, and precise output-device behavior.

## App Layers

### App Shell

The app shell owns windows, menus, keyboard shortcuts, and high-level
navigation.

Likely technology:

- SwiftUI for the main interface
- AppKit bridges where macOS-specific behavior needs lower-level control

### Playback Engine

Playback is split so future codecs do not become transport concerns:

- `SystemPCMSourceLoader` validates first-release file types and opens files.
- `PCMTrackSource` owns the decoded-file handle and immutable track metadata.
- `PlaybackEngine` coordinates transport state, timing, and device changes.
- `PCMOutputEngine` owns `AVAudioEngine`, scheduling, and Core Audio routing.

Future `DSDSource` and direct-output implementations can enter beside these
types without teaching the PCM decoder about DSD or SACD images.

Early responsibilities:

- Play, pause, stop, seek
- Current track timing
- Gapless-readiness in the data model, even if not implemented immediately
- Playback format reporting

The engine models transport with typed states rather than user-facing strings.
Scheduling is frame-based so pause, seek, and output-device changes can preserve
the playback position. Source-file format, processing format, and hardware
output format are reported separately. The next queue source is opened and
scheduled before the current source finishes when their processing formats are
identical. A format boundary instead stops and rebuilds the schedule so the
output device can be matched safely.

### Output Device Layer

The output layer owns device discovery, selected device state, sample-rate
control, and exclusive-style behavior.

Exclusive Mode on macOS should be implemented honestly as a combination of:

- Direct output-device selection
- Sample-rate matching where allowed
- Hog-mode style device locking where supported
- A minimized and explicit DSP/output path

The UI can call this `Exclusive Mode`, but diagnostics should expose the
actual active behaviors.

The current prototype routes the AVAudioEngine output audio unit directly to
the selected Core Audio device. Exclusive Mode attempts hog-mode ownership,
matches the device's nominal rate to the source when supported, and reports
the actual result. Device changes and relevant Core Audio property changes are
observed live.

Audio preferences persist the selected hardware by stable device UID rather
than the temporary Core Audio object ID. When the preferred device is absent,
the device manager can use an available output without forgetting which DAC
should be selected if it returns.

### Network Stream Layer

The internet-radio path keeps transport inspection separate from audio
decoding. `StreamResolver` validates HTTP/HTTPS locations, follows a bounded
chain of M3U or PLS wrappers, recognizes HLS without treating its media segments
as independent stations, and preserves HTTP/ICY metadata as reported values.
Direct endless responses are stopped after their headers; playlist bodies are
limited to 512 KiB.

`HLSRadioSession` owns HLS transport instead of bypassing FiPlayer through an
`AVPlayer`. It resolves master and media playlists, starts near the live edge,
deduplicates media sequences across reloads, honors explicit and implicit byte
ranges, and decodes MPEG-TS or initialized fragmented-MP4 segments with
AVFoundation. The resulting floating-point PCM enters `PCMOutputEngine`, so HLS
uses the same parametric EQ, preamp, meters, device routing, and buffering rules
as files and direct radio streams. Timed ID3 title/artist frames become live
metadata. AES-128 segment decryption is rejected until its key and IV handling
are implemented and tested.

`StreamHTTPInspecting` is the test boundary between resolution policy and
`URLSession`. Direct MP3/AAC/HE-AAC and FLAC responses are separated from
interleaved ICY metadata across arbitrary network-chunk boundaries,
incrementally parsed with `AudioFileStream`, and converted to planar Float32
PCM by `AVAudioConverter`. Ambiguous `application/ogg` responses are inspected
only through their first identification packet. Ogg FLAC pages are then
reassembled into native FLAC metadata and frame packets before Core Audio.
Ogg Opus uses libopus for mono/stereo packet decoding at 48 kHz. The Ogg layer
validates page checksums and packet boundaries and applies pre-skip, output
gain, and end-granule trimming. Vorbis remains unsupported. Complete
metadata blocks are decoded as UTF-8 with a Latin-1 fallback, normalized into
station/artist/title identity, and deduplicated before updating the player and
macOS Now Playing information. A high/low watermark budget suspends network
input before decoded buffers can grow without bound.
Those buffers enter the same `PCMOutputEngine` player node as local files, so
preamp, EQ, meters, device routing, and decoded sample-rate matching remain
shared rather than duplicated.

Each connection attempt owns a fresh decoder and ICY demultiplexer. The
playback coordinator keeps the selected station, metadata, DSP configuration,
and output route while retrying transient network, server, and stall failures
after 1, 2, 4, 8, and 15 seconds. Stream and attempt generation tokens reject
late callbacks. Pausing, stopping, changing output devices, or manually
retrying cancels pending work; terminal URL, certificate, and HTTP failures are
reported without retrying. The liveness watchdog distinguishes a silent network
connection from a connection that continues delivering bytes but never produces
decoded PCM, so either failure can recover instead of leaving the player in an
indefinite Connecting state.

Original-stream recording branches after ICY demultiplexing and before decoding.
It writes complete MP3, ADTS AAC, native FLAC frames, or Ogg FLAC pages unchanged
on a dedicated serial queue. An incomplete tail is discarded at a connection
boundary so a retry cannot join two partial packets. FLAC reconnects start
numbered part files because independent FLAC/Ogg containers cannot be safely
concatenated; the sidecar lists every resulting audio file. Audio and a versioned
JSON sidecar are staged beside the selected destination and moved into place only
after all files are complete. Clean-conversion recording receives decoded
Float32 buffers before they enter `PCMOutputEngine`, then writes FLAC, 24-bit
WAV, 24-bit ALAC, or a selected AAC bitrate on its own serial queue. It therefore
captures neither preamp nor EQ changes. It uses the same atomic audio-plus-sidecar
finalization; processed-output recording instead branches from the equalizer
output tap. A bounded pool of preallocated PCM buffers moves audio off Core
Audio's render thread before encoding, and overloads, dropped frames, plus
timestamped preamp and EQ changes are preserved in the technical sidecar.

For unencrypted HLS, the recorder saves each complete segment accepted by the
playback decoder and its initialization bytes before DSP. Requested byte ranges
are stored as standalone local resources. A reconnect, sequence gap,
discontinuity, or initialization change starts another offline playlist rather
than concatenating unrelated timelines. Reconnecting at the live edge can
replay overlapping segments in a new part. The archive folder and its sidecar
are staged together; the sidecar lists the local playlists in capture order.

### DSP Graph

The DSP graph owns processing that changes the audio signal.

Initial graph:

- Input gain
- Graph EQ
- Output gain / limiter safety if needed
- Analyzer taps

The EQ should avoid an artificial band limit. Internally, each band can start
as a biquad filter. The system should be designed so future optimization can
batch, suspend, or render filters efficiently without changing the user model.

The active PCM path is now
`player -> preamp EQ unit -> custom parametric EQ -> main mixer -> output`.
Input and post-EQ taps feed a lock-free atomic peak accumulator, which the main
actor reads at UI cadence. The preamp supports `-24...+12 dB`, persists its
setting, and has an exact audio-unit bypass. Floating-point values above full
scale are not limited, allowing the headroom meter to report a real overload
instead of concealing it.

The custom in-process EQ audio unit consumes atomic configuration snapshots and
runs a double-precision transposed-direct-form-II cascade without allocating or
locking on the render thread. Swift owns the persistent filter model and exact
magnitude/phase evaluation. Both UI and kernel receive coefficients from the
same implementation. A 128-section processing budget bounds callback cost
without imposing one fixed number of user bands.

### Offline Analysis

Offline analysis decodes files in bounded chunks and keeps measurement state
separate from playback. The first professional metric is a streaming
TT/DR14-style DR score. Its three-second block statistics remain available to
the technical report while the default interface presents only the rounded DR
score and full-track RMS. See `docs/ANALYSIS.md` for the exact contract and
validation boundary. Analytic reference vectors cover the original 44.1 kHz
block-size correction, remainder-block behavior, loud-block selection,
second-highest peak and short-signal fallback, channel aggregation, and final
rounding.

The same PCM pass feeds `R128Analyzer`, a Swift owner around an opaque C bridge
to the vendored libebur128 implementation. Loudness/LRA and true peak use
separate library states: this keeps end-of-file FIR flushing out of integrated
loudness and LRA while still capturing the final inter-sample peak. The result
model stores integrated LUFS, LRA, relative gate, and overall and per-channel
true peak. These values are confined to technical UI and report sections so
the default analysis remains concise.

Completed batches are converted into immutable `AnalysisHistoryEntry` values.
`AnalysisHistoryStore` writes a versioned JSON archive atomically under the
user's Application Support directory, retaining the newest 50 sessions. The
controller owns current and historical state; reopening history replaces only
the current presentation and never reruns PCM decoding. The storage protocol is
injected in tests so persistence, retention, reopen, and deletion behavior can
be verified without touching user data.

Metadata inspection runs alongside PCM scanning through AVFoundation's
asynchronous common and format-specific metadata APIs. It normalizes container
tags into a small immutable model while stream-derived codec properties remain
separate. A missing encoder tag is never inferred from the codec name.

### Library and Queue

The library owns indexed music metadata. The queue owns the current playback
order and temporary drag-and-drop sessions.

Early scope:

- Drag files into the player
- Queue local files
- Persist recent files and playback settings later

## First Prototype

The first working prototype should prove one thing:

> FiPlayer can play a local file through a chosen macOS output device and
> accurately show what is happening.

That means the first build does not need a full library, themes, streaming,
or complex preferences. It needs a trustworthy engine.

## Initial Module Shape

```text
FiPlayerApp
Playback
OutputDevices
DSP
Library
Shared
```

## Risks To Resolve Early

- How much exclusive-style device control is practical across common macOS
  devices and DACs
- Whether AVAudioEngine gives enough routing and format control for the first
  version, or whether lower-level Audio Units are needed sooner
- CPU and latency behavior with large EQ band counts
- Analyzer accuracy and performance when paired with live EQ editing
