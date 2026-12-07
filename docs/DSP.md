# DSP Contract

## Active Signal Path

PCM playback currently uses this AVAudioEngine path:

```text
AVAudioPlayerNode -> AVAudioUnitEQ global gain -> main mixer -> output device
```

The EQ audio unit contains one bypassed placeholder band. Only `globalGain` is
active. The graph EQ model remains disconnected until each filter is verified.

## Preamp

- Range: `-24.0...+12.0 dB`
- Resolution: `0.1 dB` in the interface
- Default: enabled at `0.0 dB`
- Bypass: the audio unit's effect bypass, producing unity gain
- Persistence: gain and bypass state are stored in user defaults

FiPlayer does not insert a limiter or clip samples in the preamp stage.
AVAudioEngine's floating-point path may exceed amplitude `1.0`; that condition
is measured and shown as an overload so users can lower the preamp deliberately.

## Live Metering

Taps immediately before and after the preamp calculate independent left and
right absolute sample peaks. A four-channel C11 atomic maximum transfers input
and output peaks to the main actor without locking the audio callback. Mono is
mirrored to both display channels. For files with more than two channels, the
live stereo meter displays the first two channels while the playback path stays
unchanged.

The output meter refreshes at 60 Hz with immediate attack, a 45 dB/s release,
a 1.0-second peak hold, and independently latched left/right clip indicators.
The atomic bridge distinguishes an observed zero-amplitude audio buffer from a
UI read where no audio callback occurred. Missing callbacks leave the bars
unchanged, while real digital silence starts the release immediately.
Its horizontal scale reserves a silence position before the finite range from
`-50 dBFS` to `+6 dBFS`. The bars use raw 60 Hz intervals, while input peak,
output peak, and headroom show the maximum from a 250 ms window at 4 Hz. This
keeps the numbers readable and prevents an audio-callback boundary from briefly
displaying silence. Overloads above `0 dBFS` hold the separate text warning for
two seconds.

This is a sample-peak headroom meter, not a live true-peak meter. Inter-sample
peaks can exceed the displayed headroom; FiPlayer's offline R128 analyzer
remains the authoritative true-peak measurement.

## Verification

Automated tests cover:

- Exact bypass and 0 dB unity behavior
- Decibel-to-linear conversion and range clamping
- Positive and negative gain
- Floating-point output above full scale
- Meter headroom and clipping semantics
- Settings persistence and clipping-warning hold time
- Playback-to-output configuration and meter propagation
- Float64 interleaved stereo separation
- Float32 non-interleaved stereo separation and mono mirroring
- Meter scale, attack, release, peak hold, and clip reset behavior
- Explicit callback-presence handling and immediate digital-silence release
- Stable quarter-second numeric peak aggregation
- Offline AVAudioEngine rendering at 44.1 kHz stereo and 192 kHz mono

The next DSP milestone must verify one real parametric filter offline before
the unlimited graph EQ interface is activated.
