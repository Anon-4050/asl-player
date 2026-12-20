# Asl findings

Two short write-ups from building a Windows media player around mpv. Each says what we tried, what we measured, and where
it failed.

- [Finding the black bars before the first frame](crop-before-first-frame.md): sample the whole file, decide the crop once
  before the first frame, remember it per file.
- [One gain per track, set from the whole track's true peak](whole-track-true-peak-gain.md): measure the whole track on
  the path that plays, apply one static gain so the true peak lands at -1 dBTP.

**Everything in these files was measured on one PC.** We have no result from another machine, drive, GPU or output
device, and the files mark each claim accordingly. Neither write-up claims the idea is unique; both say what we did not
test and one names a case where the method failed (a slow USB drive).

## Reproducing, in outline

Crop: pick 12 points between 8 % and 92 % of a file; at each, read one keyframe and run a black-border detector on three
strips per axis; take the most common bar size per side across time and strips; apply the decision before playback
starts, with a hard deadline (we used 1.0 s) after which the file plays uncropped; store complete answers per file.
Check against a 24-frame sweep of each file.

True-peak gain: decode the whole file through the same filter chain that plays it; measure true peak with 4x
oversampling; gain = -1 dBTP minus that peak; capture the player's float output and measure it again with an independent
tool to confirm the delivered peak.

These are findings, not a release. Nothing here is a download, and no support is promised.
