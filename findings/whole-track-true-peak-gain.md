# One gain per track, set from the whole track's true peak

**Status: findings from one PC. Not a benchmark, not a claim about other machines.**

## Summary

Quiet and loud files on the same listening chain sound very different. We tried a deliberately narrow fix. Measure the
whole track by decoding it (no listening needed), through the same processing the player will use, and apply **one
static gain** per track so its true peak lands at -1 dBTP: down if it would exceed that, up if it has room. No
loudness normalisation, no compression, no limiting. A track is only raised after the whole file has been measured; a
file not yet measured gets a conservative cut, never a raise.

On one Windows PC the method delivered true peaks within about 0.1 dB of the -1 dBTP target on every path where it applied a raise (the binaural path was deliberately
not raised).
It also showed what it cannot do: it fixes headroom, not loudness. On our chain, loudly mastered music and a dynamic film at the same true peak still differed
by about 12 dB in loudness. That is a stated limit, not something we claim to have solved.

## The problem

On the test PC the listening chain was USB headphones with a binaural (3D) renderer and an equaliser. That chain raises
the true peak of a track by 3 to 8 dB over the source. A rule that keeps the true peak under -1 dBTP therefore has to cut
every track by that much, so tracks end up quiet and, because source files differ a lot in how loud they were mastered,
uneven. 5.1 films were the worst case: before the whole file was measured, a cautious guard cut them by roughly 14 to
16 dB, and their stored loudness sat at a median of about -26 LUFS against about -15 LUFS for music.

## The method

1. **Measure the whole track, not the part played.** The track is decoded start to finish (without playback) through the
   same filter chain that plays it (equaliser, downmix or renderer as applicable) and its **true peak** is measured with
   4x oversampling. The result is stored against the file.
2. **One static gain, in dB.** `gain = -1 dBTP - measured true peak`. It can be negative (cut) or positive (raise). It
   is set before the first audio sample for a file that is already measured, so the level does not change during play.
3. **Raise only after a whole measurement.** A raise needs a complete measurement of the whole file on the path that is
   playing. A partial measurement, or a measurement taken on a different path, never raises.
4. **A first-watch guard before that.** A file with no complete measurement plays with a conservative cut (never a
   raise). When its whole-file measurement lands, a single announced step moves it, ramped over a fraction of a second
   when it goes up.
5. **Multichannel gets one linked gain.** A 5.1 or 7.1 file is measured per channel and gets one gain for all channels,
   set from the largest per-channel true peak. Channels are never gain-adjusted separately.
6. **Bounds.** The raise is capped (default +12 dB, never more than +20 dB). A measurement below -40 dBTP is treated as
   broken or near-silent and not raised. A raise is allowed only on paths that were checked by capturing the real output
   (see below); other paths keep the cut-only rule.
7. **Volume afterwards.** The player's own volume control acts after this chain, so a volume above 100 % can push the
   delivered peak back over 0 dBFS. We therefore also compute the delivered true peak after the volume change and show
   a single notice when it would clip. This stage is in daily use on the test PC since 18 Dec 2026; its numbers below come from the test captures.
8. **User control.** The raise cap is a plain setting. 0 means never raise.

## Evidence (one PC)

**Raise on real files.** Of 437 stereo tracks whose whole-file measurement was complete, 122 would be raised: median
+5.3 dB, 90th percentile +7.3 dB, largest +12.2 dB. A cap of +12 dB leaves 121 of the 122 at the full -1 dBTP target.

**Delivered true peak, measured by capturing the audio output (floating point) and measuring it with an external
tool.** Planted or real measurements, raised to target:

| Path | Before (no raise) | After |
|---|---|---|
| Stereo, 48 kHz fixture | -9.0 dBTP | -1.0 dBTP |
| Stereo with equaliser | -6.98 dBTP | -1.01 dBTP |
| Stereo MP3 and a stereo-in-video file (two real files) | -7.13 / -7.14 dBTP | -1.03 / -1.04 dBTP |
| 5.1 source folded to a stereo output | -3.76 dBTP | -1.00 dBTP |
| 5.1 to a 6-channel output, one linked gain | per-channel source -11.0 dBTP | -1.00 dBTP (derived from the per-channel source peak plus the applied gain) |
| 7.1 to an 8-channel output | per-channel source -11.0 dBTP | -1.00 dBTP (derived the same way) |
| Six real 44.1 kHz music masters played on a 48 kHz output | -6.2 to -10.8 dBTP | -1.09 to -0.99 dBTP (6 files, after resampling) |

The binaural (3D) stereo path was **not** raised: it reached -7.16 dBTP and stayed there on purpose, because its stored
measurements cannot yet be tied to the exact renderer settings that were used.

**Why a quiet track stayed quiet (a diagnosis, not a fix).** On the same PC a loudly mastered reference track played at
about -13.7 LUFS and the library's music median was about -14.8 LUFS, while 5.1 films measured about -25.8 LUFS median.
At a fixed -1 dBTP target, a loud master and a dynamic film still differ by about 12 dB in loudness on this chain. Closing
that gap needs loudness levelling or a true-peak limiter, which this method deliberately does not do. In the same
library, 26 of 434 stereo tracks were held at 0 dB because their path was not yet verified by capture.

**The volume stage.** In a test on one 60-second track, mpv's volume at 130 % added +6.84 dB in the float capture
(equal to 60·log10(1.3)); the delivered true peak computed in the player matched the captured one within 0.02 dB at
100 %, 115 % and 130 % (0.016, 0.014, 0.019 dB). The cost of that extra meter was about +1 % of one CPU core in a
60-second comparison (one noisy earlier run showed +1.5 %).

## Limits and what we did not show

- **One PC.** The tests ran on one Windows PC with one USB headphone chain. We have no result from any other machine,
  output device, operating system or operating mode, and we make no claim they would agree.
- **Fixes headroom, not loudness.** Quiet films stay quieter than loud music after this method; the gap we measured
  (about 12 dB) remains. Do not read this as "quiet films are fixed".
- **The level is set at the player's own output.** What the operating system, a spatial-sound stage or the device
  does after that point is outside what we measured or control.
- **Not loudness normalisation.** The method aims at a delivered true-peak ceiling of -1 dBTP, and we confirmed it only on the paths listed above. It does not equalise
  loudness between tracks, and we measured a gap of about 12 dB between loudly mastered music and a dynamic 5.1 film
  on our chain.
- **5.1 films were not covered by real end-to-end measurements.** Films raise only after their whole-file measurement is
  done. When the raise was first enabled, no film on the test PC had a complete multichannel measurement. A background
  scan of the library has since completed whole-file measurements for real 5.1 films on the played path (still running at
  the time of writing), but we did not capture a real film's delivered output end to end. The film rows above therefore
  come from planted measurements on test files and from real music, not from real films played end to end.
- **The first-watch guard cuts hard on a 3D plus equaliser chain.** Before a film is measured, the guard played it
  roughly 14 to 16 dB down on that chain. That is the price of never raising an unmeasured file, and it is audible.
- **The delivered peak after the operating system.** We measured the player's output, not what a spatial-sound or
  hardware stage after the output does to it.
- **Playback speed other than 1x, and the player's own audio filters applied after the measurement point, were not
  tested.**
- **The cost of measuring.** Both methods measure the whole file, and that work has to happen somewhere. A first play
  of an unmeasured file uses the safe path: the gain only lowers, never raises, so that first play is quieter than it will be once measured. Our plan is to measure each file once per sound path (a different headphone, equaliser or 3D choice is a different path and is measured again) in the background.
  **That background pass is design, not a finished feature.** Running at low priority, giving way to playback, staying
  off on battery, a visible stop control, and a results store that survives moving or renaming files are planned and
  not built; today the background measuring is test tooling, not something a user can see or stop. The speed below is
  an estimate from a dry run on one PC, not a completed run: about 139 hours of films read in roughly 7.1 to 7.6 hours,
  which is about 18 to 20 times real time. We will replace it with a measured figure once a pass has finished. We have
  not measured its effect on battery life or on other work on the PC.
- **No claim of uniqueness.** Other players normalise loudness or album gain; we did not find a player that measures
  true peak on the processed path and sets one static gain for it, but we did not survey every player and do not claim
  that none exists.
