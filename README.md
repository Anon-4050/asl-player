# Asl

Asl (Urdu: "original, true") is a Windows media player built around [mpv](https://mpv.io). It reads each file's facts,
picks what to do with them, and tells you what it did.

This repository starts with what we learned while building it:

- [Findings](findings/README.md): two write-ups.
  - Crop measured before the first frame and remembered per file.
  - One gain per track, set from the whole track's true peak on the path that actually plays.

Two small scripts that bring these two pieces to a plain mpv install will follow here once one known gap is fixed: a missed
crop on a slow drive is not yet finished in the background. The full player comes later.

## Tested on one PC

Everything here was developed and checked on a single Windows 11 laptop (Intel + NVIDIA RTX graphics, HDR OLED panel,
headphones). The results are measured, but not yet on other hardware. Reports from other PCs are welcome: open an issue.

## Status and support

These are findings, not a release. Nothing here is a download yet, and no support is promised; issues are read when time
allows.

## Licence

Text: [CC BY 4.0](LICENSE.md). Code, when it is added: GPL, as stated in its own files.
