# FiPlayer Audio Analysis

FiPlayer keeps each analysis metric explicit so similarly named measurements
are not treated as interchangeable.

## DR v1

The current `DR` score is a streaming TT/DR14-style offline measurement:

1. Decode each channel to normalized PCM without changing its sample rate.
2. Divide each channel into non-overlapping three-second blocks. For reference
   compatibility, 44.1 kHz uses 132,480-frame blocks and an exact block
   multiple retains the reference algorithm's zero-valued remainder segment.
3. Measure sine-normalized RMS and sample peak for every block.
4. Select the loudest 20 percent of RMS blocks, with at least one block.
5. Calculate their quadratic mean and compare it with the channel's
   second-highest block peak. A one-block track uses its only peak, and a
   zero-valued remainder peak falls back to the highest real peak so exact
   three-second files remain measurable.
6. Average the channel DR values and round to the nearest even integer.

The calculation includes every frame in a final partial block and safely
handles the reference implementation's historical end-of-file edge cases.
Analytic reference vectors now lock block sizing, loudest-20-percent
selection, second-highest peak selection and its short-signal fallback,
stereo averaging, and rounding.
It remains intentionally identified as `TT DR reference v1` rather than
claiming bit-exact parity with closed-source meters. A corpus of real releases
must still be compared against the current foobar2000 DR Meter and another
trusted offline implementation before making that claim.

The technical report records each channel's unrounded DR, reference peak,
loud-block RMS, and selected block count. These values make disagreements
traceable instead of hiding them behind the rounded score.

## Album DR

For a completed batch, FiPlayer calculates album DR as the arithmetic mean of
the available integer track DR scores, rounded to the nearest even integer.
Tracks without a valid DR score, such as digital silence, are excluded rather
than treated as `DR0`. Minimum and maximum track DR are reported separately.

The batch summary also records total duration, successful and failed file
counts, codecs, and sample rates. Mixed sample rates are reported explicitly;
they are not converted merely to make the summary uniform. Sorting the table
does not change the original track order used by exported reports.

## Distinct Measurements

- `RMS` is the ordinary full-track root mean square level.
- `DR` estimates dynamic density in the loudest parts of music.
- `Integrated LUFS` measures programme loudness with BS.1770 K-weighting and
  absolute and relative gating.
- `LRA` measures the distribution of short-term loudness. It is not a
  replacement for the TT/DR score.
- `Sample peak` is the largest decoded sample. `True peak` reconstructs
  inter-sample peaks and is reported in dBTP.

## R128 Loudness And True Peak

FiPlayer streams decoded, interleaved PCM into a small C bridge around
libebur128 1.2.6. The loudness state calculates integrated programme loudness,
the relative gate, and loudness range according to the ITU-R BS.1770 and EBU
R 128 family of recommendations. A separate true-peak state allows the FIR
interpolator to be flushed at end of file without adding artificial silence to
the loudness measurement.

True peak uses libebur128's polyphase FIR interpolation: 4x below 96 kHz, 2x
below 192 kHz, and sample peak at 192 kHz and above. FiPlayer records both the
maximum file value and each channel's value. Digital silence is shown as
unavailable instead of inventing a finite LUFS or dBTP value.

The default result view and standard foobar-style report remain intentionally
compact. Integrated LUFS, LRA, true peak, relative gate, and channel true peaks
appear only under Technical Details or in a technical report.

Automated vectors cover a -23 LUFS stereo reference tone, a two-level 10 LU
programme, an inter-sample peak, digital silence, and equivalence between a
single input buffer and irregular streaming chunks. These are deterministic
regression tests, not a claim of laboratory certification. Conventional mono
through 5.1 channel order uses libebur128's standard map. Explicit mapping and
certification of 7.1 and immersive layouts remain future validation work.

## Analysis History

Every successfully completed scan with at least one result is archived
automatically. The History workspace shows the session date, title, track
count, album DR, duration, and codec summary. Opening a session restores its
complete track results, failures, metadata, and technical measurements, so its
standard or technical report can be exported without decoding the files again.

FiPlayer keeps the newest 50 sessions in
`Application Support/FiPlayer/AnalysisHistory.json`. The versioned JSON archive
stores measurements and original file paths, but never audio samples or copied
media. A cancelled scan is not archived. Sessions can be deleted individually,
and clearing all history requires confirmation.

## Metadata Inspection

FiPlayer loads both common and format-specific AVFoundation metadata. The
normalized fields are title, artist, album, album artist, track number, disc
number, genre, year, and encoder. Common ID3 and iTunes/MP4 identifiers are
recognized, including binary `trkn` and `disk` number atoms.

Codec properties are kept separate from descriptive tags:

- Codec, bit depth, sample rate, and channel count come from the audio stream.
- `Lossless` currently identifies PCM, FLAC, and ALAC. AAC, MP3, and AC-3 are
  identified as `Lossy`; unfamiliar formats remain `Unknown`.
- Encoder identifies the application or encoder tag only when the container
  provides one. `Not tagged` does not guess an encoder from the codec.
- Missing bit depth is shown as `Unknown`, because lossy containers often do
  not expose a meaningful source PCM depth.

Metadata loading failure does not invalidate level or DR analysis. The file is
still analyzed and its absent fields are reported as untagged.

## References

- DR14 T.meter mathematical description:
  <https://simon-r.github.io/dr14_t.meter/algorithm.html>
- foobar2000 DR Meter component description:
  <https://www.foobar2000.org/components/view/foo_dr_meter>
- DR14 T.meter album workflow:
  <https://simon-r.github.io/dr14_t.meter/how_to_use.html>
- MAAT overview of offline DR and its distinction from LRA:
  <https://www.maat.digital/drmeter/>
- ITU-R BS.1770-5, Algorithms to measure audio programme loudness and
  true-peak audio level:
  <https://www.itu.int/rec/R-REC-BS.1770-5-202311-I/en>
- EBU Tech 3341, Loudness Metering: EBU Mode:
  <https://tech.ebu.ch/docs/tech/tech3341.pdf>
- EBU Tech 3342, Loudness Range:
  <https://tech.ebu.ch/docs/tech/tech3342v2_0.pdf>
- libebur128 source and license:
  <https://github.com/jiixyj/libebur128>
