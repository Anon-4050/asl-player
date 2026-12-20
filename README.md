# Asl

Asl (Urdu: "original, true") is a Windows media player built around [mpv](https://mpv.io). It reads each file's facts,
picks what to do with them, and tells you what it did.

What is here:

- [Findings](findings/README.md): two write-ups.
  - Crop measured before the first frame and remembered per file.
  - One gain per track, set from the whole track's true peak on the path that actually plays.
- [Scripts](scripts/): the same two pieces as single-file scripts for a plain mpv install.
  - [asl-crop.lua](scripts/README-asl-crop.md): crops black bars before the first frame and remembers the answer per file.
  - [asl-gain.lua](scripts/README-asl-gain.md): sets one static gain per file so its true peak lands at -1 dBTP.

  Each needs ffmpeg (crop) or mpv itself (gain), runs only inside mpv, starts nothing that outlives the player, changes no
  system setting and writes only under mpv's own config folder. Remove a script and its state file to uninstall.

The full player comes later.

## Tested on one PC

Everything here was developed and checked on a single Windows 11 laptop (Intel + NVIDIA RTX graphics, HDR OLED panel,
headphones). The results are measured, but not yet on other hardware. Reports from other PCs are welcome: open an issue.

## Status and support

These are findings and two small scripts, not the player. No support is promised; issues are read when time allows.

## Licence

Text: [CC BY 4.0](LICENSE.md). Scripts: GPL-2.0-or-later ([scripts/LICENSE](scripts/LICENSE)).
