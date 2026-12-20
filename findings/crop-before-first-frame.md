# Finding the black bars before the first frame

**Status: findings from one PC. Not a benchmark, not a claim about other machines.**

## Summary

Most players that remove black bars (letterbox and pillarbox) look at the picture while it plays. The first frames
appear with the bars, then the picture jumps when the crop lands. We tried the opposite: before the first frame is
shown, sample the whole file with a handful of cheap keyframe reads, decide the crop once, remember the answer per file,
and never move the picture after playback starts.

On one Windows PC, with files on a fast internal SSD, this decided correctly on every file we tried and added roughly
0.3 to 0.6 s (offline medians) before the first frame on a first play (and nothing on a later play of the same file).
On a slow external USB hard drive it failed: the work did not fit in the one-second budget on six of eight plays, so
those plays showed the bars. That limit is stated again at the end, and it is the main thing to read before trusting
this method on your own machine.

## The problem

A film with bars baked into the frame is wasted screen area. An automatic crop needs to look at the picture to find
the bars. If it looks only after playback has started, you see the uncropped picture for a moment and then the picture
resizes or jumps. If it looks at one moment only, a dark scene, a title card or a logo can mislead it: a logo that sits
half inside a bar fools a single-frame measurement, and a film that mixes aspect ratios (some scenes wider than others)
has no single right answer from one sample.

## The method

1. **When.** On every play, before the video decoder opens, the player asks for the crop decision and waits for it, up
   to a hard deadline of 1.0 second. If the answer is not complete by the deadline, the file plays uncropped and
   nothing is stored. We never guess from a partial answer and never change the picture after the first frame.
2. **What is sampled.** Twelve points spread across the file, from 8 % to 92 % of its length, one keyframe read at each
   point (a keyframe is cheap to seek to and decode). The first and last 6 % of a file do not decide anything, so
   studio logos and end cards are ignored.
3. **How each sample is read.** The frame is split into three strips along each axis. Each strip is measured separately
   with an ordinary black-border detector. A logo or a burnt-in label in one strip then only spoils its own strip.
4. **How the answer is chosen.**
   - For each side, the most common result over time and across strips wins, so a logo that appears half the time does
     not set the crop.
   - If one side cannot agree but the opposite side does, a strip that mirrors the opposite side is taken (the smallest
     bar of those, so the choice is never deeper than the evidence).
   - If the file really mixes aspect ratios, the crop is the largest frame that appeared (nothing is cut that was ever
     picture), and bars that are black in every sample are still removed.
   - Pixel shapes (non-square storage) are handled: aspect ratios are judged in display units.
   - The result is moved to the nearest standard aspect ratio (for example 16:9, 1.85, 2.35, 2.39) when it lies close
     to one.
5. **Remembering.** A complete decision is stored against the file's content, so the same file costs nothing on the
   next play. A user's manual crop on a file wins over the automatic one and is remembered per file, with Auto still
   the default for files without one.

## What we measured (one PC)

All of the following are from one Windows 11 PC with an NVIDIA GPU. Nothing here was repeated on another machine.

**Correctness, offline, fast internal SSD.** We compared the decision against a "truth" built from a 24-frame sweep of
each file, with a 2-pixel tolerance:

- 152 decisions over 16 files (a mix of letterboxed, pillarboxed, 720p to 2160p, HDR, mixed-aspect and files with logos
  or promotional labels inside the bars; several sampling variants and repeats): **0 pictures cut and 0 bars left**.
- The previous version of the rule, run on the same samples, left bars in 16 of the same 152 decisions and cut nothing.
- A separate sweep of 42 downloaded files: 0 wrong.
- These offline tests used the player's measurement code outside the player, so they test the decision, not the full
  player.

**Time before the first frame, offline, files on a fast internal SSD.** Twelve keyframe points read together:
median 0.33 to 0.48 s at 720p and 1080p, 0.41 to 0.62 s at 2160p on a file already in the system cache, and 0.40 to
0.79 s the first time unread files were touched. These are offline timings; inside the player the same job competes with
the player's own start-up work. An earlier version of the rule that ran beside playback took 0.76 to 2.72 s inside the
player against 0.35 to 1.29 s offline on the same kind of file, so expect real start-up time to be somewhat higher than
the offline figures. We did not repeat the in-player timing run for the final rule.

**Reuse.** A file with a stored complete decision gets the same crop with no measurement (0 s added). Only complete
12-point answers are stored.

## Limits and what we did not show

- **One PC.** Every number above comes from a single PC. We have no result from any other machine, drive or GPU, and we
  do not claim the method carries over. The measuring code runs on the CPU in our design, but we did not test it on other hardware.
- **A slow USB drive defeats the one-second budget.** On a slow external USB hard drive we saw eight plays: six missed
  the one-second deadline (the twelve reads took roughly 1.8 to 3.8 s in a separate timing run), so those plays were not
  cropped and, because an incomplete pass stores nothing, the same file would miss again on every play. The two plays
  that passed finished at 0.89 to 0.90 s, just inside. A fix that lets a missed pass finish in the background and store
  its result was built as a test candidate but has not been released; the released player still stores nothing after a missed pass. This is a real failure on a common kind of storage, and a similar
  miss is possible on your drive.
- **Not tested:** network links, the first play after a reboot, a very busy machine, discs and some container formats.
- **A deliberate trade.** The method adds a wait before the first frame of a first play, up to one second. It buys a
  picture that never moves afterwards. If you would rather start instantly and accept a late crop, this is the wrong
  trade for you.
- **Mixed-aspect films keep the largest frame**, so narrower scenes keep their bars inside the frame. We do not change
  the crop shot by shot.
- **The cost of measuring.** Both methods measure the whole file, and that work has to happen somewhere. A first play
  of an unmeasured file uses the safe path: crop waits at most one second and then plays uncropped. Our plan is to measure each file once per file in the background.
  **That background pass is design, not a finished feature.** Running at low priority, giving way to playback, staying
  off on battery, a visible stop control, and a results store that survives moving or renaming files are planned and
  not built; today the background measuring is test tooling, not something a user can see or stop. The speed below is
  an estimate from a dry run on one PC, not a completed run: about 139 hours of films read in roughly 7.1 to 7.6 hours,
  which is about 18 to 20 times real time. We will replace it with a measured figure once a pass has finished. We have
  not measured its effect on battery life or on other work on the PC.
- **No claim of uniqueness.** Black-bar detectors exist in other players and scripts. The part we think is worth
  reporting is the combination: whole-file sampling before the first frame, a hard deadline with "no crop" as the safe
  fallback, and a stored per-file answer. We did not survey every player and do not say nobody else does this.
