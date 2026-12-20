# asl-crop.lua: crop black bars before the first frame, remembered per file

A single-file script for stock mpv (tested on mpv 0.42, shinchiro Windows build 20261210). GPL-2.0-or-later (see the header).

## What it does
On the first play of a local video file it takes 12 keyframes between 8 % and 92 % of the file, measures the black bar on each
side with ffmpeg's `cropdetect` (three strips per side; the middle value wins, so a logo or subtitle in a bar does not widen the
crop), decides one rectangle and sets mpv's `video-crop` **before the first frame**. A mixed-aspect file keeps its maximum frame.
The result is stored per file, so the next play crops at once with no measuring. The key is a hash of 64 KB from the start, middle
and end of the file plus its size, so the memory survives a rename or a move.

If the pass does not finish within `pass_s` (1.0 s) the file plays uncropped this time, but the pass **runs on in the background**
(up to `late_s`, 60 s) and stores its result when it is complete, so the next play crops at once. A partial pass (a point that
did not answer, or a pass past `late_s`) is never stored. This is what happens on a slow or cold disk on a first play.

## Install
1. Put `asl-crop.lua` in mpv's `scripts` folder (`portable_config/scripts` or `%APPDATA%/mpv/scripts`).
2. Put `ffmpeg` on PATH, or set `ffmpeg=<full path>` in `script-opts/asl-crop.conf`.

## Options (`script-opts/asl-crop.conf`, or `--script-opts=asl-crop-<key>=<value>`)
| key | default | meaning |
|---|---|---|
| enabled | yes | switch the script off without removing it |
| ffmpeg | (PATH) | full path of ffmpeg |
| store | `~~state/asl-crop.json` | where results are remembered |
| pass_s | 1.0 | longest wait before the first frame, seconds |
| late_s | 60 | longest the background pass may run after pass_s |
| store_max | 2000 | files remembered; the oldest go first |

## Nothing is left running
The only processes it starts are short ffmpeg runs (one keyframe each), owned by the player and stopped when mpv shuts down.
They are time-bounded (the late pass by `late_s`). Nothing is scheduled, detached or started at logon.

## The fallback
Any of these leaves mpv exactly as it would be without the script, with one log line and no dialog: ffmpeg not found, a stream
or URL, an unreadable file, no video track, a portrait picture, a pass that did not finish in time (this play only), an error in the selector.
The script writes only its store file and mpv's `video-crop` property (cleared when the file ends).

## Stands back
It never overrides a crop that is already there: a file with a container crop, or a `video-crop` you set yourself (mpv.conf or command line), is left alone (one log line).

## Not covered
The profile guess (movie or web video) comes from the file name, extension and codec.
