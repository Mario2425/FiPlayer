# DSP Contract

## Active Signal Path

PCM playback currently uses this AVAudioEngine path:

```text
AVAudioPlayerNode -> preamp -> FiPlayer parametric EQ -> main mixer -> output
```

The preamp uses `AVAudioUnitEQ` global gain. FiPlayer's custom in-process audio
unit owns the parametric EQ and uses the same coefficients as the response
graph. The post-DSP meter tap is after both stages.

## Preamp

- Range: `-24.0...+12.0 dB`
- Resolution: `0.1 dB` in the interface
- Default: enabled at `0.0 dB`
- Bypass: the audio unit's effect bypass, producing unity gain
- Persistence: gain and bypass state are stored in user defaults

FiPlayer does not insert a limiter or clip samples in the preamp stage.
AVAudioEngine's floating-point path may exceed amplitude `1.0`; that condition
is measured and shown as an overload so users can lower the preamp deliberately.

## Parametric Equalizer

The live EQ supports bell, low shelf, high shelf, low pass, high pass, band
pass, notch, and tilt shelf filters. Low- and
high-pass filters provide `6`, `12`, `18`, `24`, `36`, and `48 dB/oct` slopes.
Frequency is constrained to `10 Hz...98%` of Nyquist, gain to `-24...+24 dB`,
and Q to `0.1...24`.

The magnitude and unwrapped-phase plots use FiPlayer's double-precision biquad
model. Live playback is hosted by an in-process `AVAudioUnitEQ` bank. The custom
C biquad kernel and all-pass response model remain covered by unit tests, but
are not inserted into the playback graph until their Audio Unit host can be
integrated without runtime component registration.

There is no fixed user-facing band count. A configuration may use up to 128
biquad sections as a real-time safety budget; one filter can consume multiple
sections at steep slopes. The add and duplicate controls stop at that budget
instead of silently drawing filters the audio kernel cannot render. Disabled
bands reserve their section cost, and edits that would exceed the budget are
rejected. Settings and the global bypass state persist locally.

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
- Bell gain and first-/second-order all-pass response contracts
- Finite, stable coefficients for every filter and slope at 44.1, 48, 96, and
  192 kHz
- Relative stop-band attenuation for 12 and 48 dB/oct filters
- Real-time C-kernel output against the exact predicted magnitude response

These deterministic checks establish the implementation contract. They do not
replace listening tests, external analyzer measurements, or hardware coverage
required before a stable release.
