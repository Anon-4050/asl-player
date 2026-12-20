# asl-gain.lua: one static gain per file, true peak at -1 dBTP

A single-file script for stock mpv (tested on mpv 0.42, shinchiro Windows build 20261210). GPL-2.0-or-later (see the header).

## What it does
It measures the true peak of the whole audio track and sets mpv's `volume-gain` to `target - true peak` (target -1 dBTP):
down as far as needed, up at most `max_raise_db` (12) and only after the **whole** track was measured. One gain for all channels
(linked, never per channel). No compression, no limiter, no loudness target, no EQ: the dynamics are untouched, only the level moves.

The measurement is a second mpv process, started without video or sound, running the `ebur128` filter (4x oversampled true peak)
over the track as fast as it decodes (a film takes seconds to a minute or two), on the channel layout mpv's audio output is
actually using. It is mpv's own decoder and downmix, so it is the peak of what the stock player plays. The summary has 0.1 dB
resolution, so the result is good to about 0.05 dB.

First-watch guard: until the measurement is back, a stereo track plays at `guard_stereo` (0 dB) and a multichannel track at
`guard_multi` (-8.5 dB); the guard only lowers. A file measured before starts at its final gain.
The result is stored per file (hash of 64 KB at start, middle and end plus the size) and per output layout.

## Install
Put `asl-gain.lua` in mpv's `scripts` folder. Nothing else is needed. The measuring mpv is found next to `portable_config`
(a portable install), else on PATH or in a usual install folder (Program Files\mpv, %LOCALAPPDATA%\Programs\mpv, scoop), or set `mpv=<full path>`.

## Options (`script-opts/asl-gain.conf`, or `--script-opts=asl-gain-<key>=<value>`)
| key | default | meaning |
|---|---|---|
| enabled | yes | |
| target | -1.0 | dBTP |
| raise | yes | allow a quiet file to be raised |
| max_raise_db | 12 | the most a file is raised (bound 20); a peak below -40 dBTP is never raised |
| guard_stereo / guard_multi | 0 / -8.5 | dB until the measurement is back |
| mpv | | full path of mpv for the measurement |
| store | `~~state/asl-gain.json` | |
| measure_timeout | 1800 | seconds; then the guard stays |
| store_max | 3000 | |

## Nothing is left running
The measurement is a child mpv owned by the player: it is stopped when mpv shuts down, and it also watches its parent and quits
within about 2 s if the player is killed or crashes. It is time-bounded (`measure_timeout`). Nothing is scheduled, detached or
started at logon.

## The fallback
Any of these leaves mpv as it would be without the script, with one log line and no dialog: no mpv executable for the
measurement, a stream or URL, an unreadable file, no audio track, an incomplete measurement (the guard stays; nothing is stored).
It writes only its store file and `volume-gain` (reset to 0 when the file ends). Your own `volume-gain` setting is replaced for
files it handles. It does not touch `volume`, the device or any system setting.
