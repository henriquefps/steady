# ADR 0001: the engine is Gyroflow and FFmpeg, run as programs

Status: accepted (2026-12-26)

## Context

Steady stabilizes, trims, mixes audio and compresses. Before any code, the whole treatment was run by hand
on a Mac mini (M4 Pro) with real clips from a Sony ZV-E10 and a DJI Pocket 3, using Gyroflow's command line
(1.6.3, then 1.7.1) and FFmpeg 8.0. Everything below marked "measured" comes from that test.

## Decision

Steady does not reimplement stabilization or encoding. It runs two programs and checks their results:

- **Gyroflow** (`Gyroflow.app/Contents/MacOS/gyroflow`, GPL-3.0) for stabilization, through its command
  line. Steady runs it as a separate program and does not link its code.
- **FFmpeg** (with `hevc_videotoolbox`) for trimming, the audio mix and compression.

Both are installed on the Mac, not shipped with Steady. Each program (`ffmpeg`, `ffprobe`, `gyroflow`) is
looked for at the path the user set, then in `/Applications/Gyroflow.app`, `~/.local/bin`,
`/opt/homebrew/bin` and `/usr/local/bin`, since an app started from Finder does not get the shell's PATH. An
FFmpeg without `hevc_videotoolbox` does not count as found. A missing tool is reported as such,
with what to install.

The engine is a Swift library, `SteadyCore`, tested without the window. The window and the `steady` command,
for scripts and agents, are its callers.

## What was measured

### Stabilization

- Gyroflow recognises the ZV-E10, its lens and its motion data by itself, from the clip's own metadata:
  `gyroflow <clip> -f -p "{ 'codec': 'H.265/HEVC', 'bitrate': 150, 'use_gpu': true, 'audio': true,
  'output_path': '<file>' }"`. No preset, no lens profile to pick.
- About 3 s for a 10 s Full HD clip.
- **Its ProRes export through the hardware encoder changes the picture's levels**: grey bars at 178…33
  come out at 169…44 for a limited-range clip, in 1.6.3 and 1.7.1. The HEVC export, and ProRes with
  `'use_gpu': false`, keep the levels exactly, for limited- and full-range sources.
  `scripts/levels-check.sh` repeats that measurement.
- Asked to export a project (`--export-project`), Gyroflow writes it next to the source clip.
- Given a clip, Gyroflow 1.7.1 also opens it for writing, to make a bookmark of it, even when only asked for its motion
  data. On a card macOS then leaves a hidden 4 KB `._<clip>` file next to it. So **every program runs under
  `sandbox-exec` and can write only in Steady's temporary work folder** (and `/dev`); Gyroflow's picture and motion data
  are the same, bit for bit. Apple marks `sandbox-exec` as deprecated: on a macOS without it no program runs and every
  export fails, rather than run unprotected.
- Foundation leaves `._` files out of its listings, so only `find` or `ls` shows whether a card was written to.
- It leaves the transfer label out of its HEVC file unless told (`'encoder_options': '-color_trc bt709'`).
- A clip without motion data is rendered unchanged, with exit code 0. `--export-metadata 2:<file>` tells in
  0.3 s whether there is any, so Steady asks before it stabilizes.
- `trim_ranges_ms` in a preset cuts while rendering; the frame at its end is included. Steady puts cuts on
  frame boundaries, so Gyroflow's picture and FFmpeg's sound have the same length.
- The stabilized file's video comes from Gyroflow; its audio is taken from the original, so the Sony's
  PCM sound is encoded once.
- The DJI Pocket 3 has a gimbal; its clips are not stabilized.
- **Another cut is another movement.** Gyroflow smooths and zooms over the kept part alone: the same moment of a clip, cut and
  whole, differs in crop by up to 7 %.

**The window's preview** (`Previews`) is therefore the export's own render, with its cut and horizon, made small: 1080 pixels
on the shorter side and at most 20 Mb/s (`-maxrate`, since Gyroflow does not go below the source's bitrate by itself). A change of
the cut or the horizon makes a new one. Previews are on the Mac, at most 2 GB together with the oldest dropped first, and go
when the app quits. Against the exported file no compared frame is under 43 dB (PSNR).

### Compression

The recipe, chosen by the owner on samples of his own clips:

- HEVC, `hvc1` tag; a 10-bit source stays 10-bit; the picture's colour labels are carried over unchanged.
- **Constant quality with `hevc_videotoolbox`, `-q:v 80`, for every picture size.**
- **A ceiling on the picture's bitrate**: half of the source's for H.264 and other older codecs; all of the source's for
  HEVC, AV1, VP9 and VVC, which start out about twice as efficient, and for any clip under 0.15 bits per pixel. It is bitrate against bitrate, so a cut clip follows
  the same rule. A clip that quality 80 would take over its ceiling is encoded at an average bitrate instead (`-b:v`).
- **Only the encode at quality 80 tells whether it fits**, so it always comes first, and the encoder stops (`-fs`) once the
  file has more bytes than the whole clip may take. A clip that fits is encoded once and always gets quality 80; the
  others pay for the part before the stop, about a third of a pass in 4K.
- The average asked for is 96 % of the ceiling, since the encoder's comes out up to 4 % over in clips of a few seconds.
  When the file is still over, it is encoded again with the average lowered by as much, up to three times in all.
- **No quality score chooses anything.** On the owner's dim, noisy scenes VMAF saturates: it gave 94 to 99 to files at
  quality 60 whose skin and cloth had visibly lost their texture. At quality 80 Full HD takes 9.9 to 37 Mb/s depending on
  the scene and 4K about 132 Mb/s, more than the 97 Mb/s it was recorded at, hence the ceiling.
- Audio is copied, except PCM and mixed audio, which become AAC-LC 256k.
- The original's date, place, camera and other tags are written as QuickTime keys, the camera as
  `com.apple.quicktime.make` and `.model`, which hoard-server reads. Steady writes the keys itself: FFmpeg's
  `use_metadata_tags` also writes a second copy of the date, and readers then see "date;date". The file's
  modification date is the original's.
- The marker is one of those keys: `dev.hfps.hoard.compressed` = `v1, <recipe>, <yyyy-MM-dd>`, where the recipe
  is `hevc-vt80`, or `hevc-vt-<n>k` for an average of n kb/s. hoard-server never compresses a file that has it. The
  description file says the same in `quality` or `videoBitRate`.
- **Copy** a video that compressing would not help: one that carries the marker, or one under 0.15 bits per pixel in any
  codec (what a messaging app sends), or one whose result is not at least 20 % smaller. The original goes to the folder byte for byte,
  under its own name, extension and date, and the description file says that it was copied and why. It counts as
  exported. A clip that is also cut, stabilized or mixed is always compressed.

With compression off the file is a `.mov` for further editing: the picture and sound as recorded, Gyroflow's
picture at the source's own bitrate when stabilized (150 Mb/s when it is only a step before compression), or HEVC at `-q:v 85` when only cut (a cut on any frame needs a new encode).

Whole exports by Steady, on the test machine (M4 Pro):

| Clip | Export | Before | After | Picture | Time |
|---|---|---|---|---|---|
| Full HD, 8.5 s | compress | 58.7 MB, 49 Mb/s | 24.9 MB | 23.2 Mb/s, quality 80 | 1.6 s |
| Full HD, 8.5 s | stabilize, compress | 58.7 MB, 49 Mb/s | 23.8 MB | 22.1 Mb/s, quality 80 | 6.2 s |
| 4K, 12 s | compress | 151 MB, 97 Mb/s | 71.2 MB | 47.1 Mb/s, ceiling | 10.8 s |
| 4K, 12 s | stabilize, compress | 151 MB, 97 Mb/s | 70.9 MB | 47.0 Mb/s, ceiling | 21.3 s |
| Pocket 3 2.7K, 9.2 s | compress | 54.7 MB, 44 Mb/s | 24.8 MB | 21.3 Mb/s, ceiling | 5.7 s |

### Vertical and turned clips

A Pocket 3 held upright stores some clips vertical (1512 × 2688) and some horizontal with a mark that tells players to
turn them. FFmpeg keeps the mark. Gyroflow turns the picture itself and leaves no mark, for 90°, 180° and 270° (tried
on a Sony clip given a mark by hand); with the horizon levelled it follows gravity. Every result is checked to have the
original's shape as shown.

### Audio of the DJI Pocket 3

- The camera writes a `.WAV` next to every clip, with the same name: its own microphones, stereo, 48 kHz
  16-bit PCM. With an external microphone connected, the clip's own audio is the microphone (AAC) and the
  WAV is the camera's sound. Without one, both hold the camera's sound, and there is nothing to mix.
- A clip has two sounds to mix when the WAV is there and the clip's audio is mono, or has two identical
  channels and differs from the WAV (`Clip.hasMicrophoneSound`). Of the 63 clips on the card, 10 are mono and 8
  have identical channels: 7 of those hold the camera's own sound (similarity 0.97 to 0.99 with the WAV), and
  only clip 08 a microphone's.
- The two recordings are **not aligned**, and mixed as they are they echo. The clip's audio is the later one:
  - by exactly 2048 samples (42.67 ms) in all 52 clips without a microphone. That is the size of an AAC
    encoder's start delay, which the camera does not declare in the file;
  - by a different amount in each recording with one: 52 to 77 ms in the eight mono clips that could be
    measured, 19 ms in the stereo one. Clips recorded within two minutes of each other differ by 3 ms, so
    the offset is measured per clip and never carried from one to the next.

**How the offset is measured** (`Sources/SteadyCore/AudioMix/`). Both sounds are cut into separate windows of
4.1 s at 16 kHz and cross-correlated with every frequency from 200 to 7 500 Hz given the same weight
(GCC-PHAT): that ignores how differently the two microphones hear and keeps when each sound happens. Each
window gives an offset within ±250 ms and a strength, the peak over the average level of the range. A window
counts from strength 12, if its peak is also 1.2 times the next best one (a hum matches everywhere). The clip
is measured when two windows agree within 10 ms, or one alone has strength 25, and at least two thirds of the
counted windows agree. The offset is their median.

| Clip | Length | Offset | Strength | Windows | Below 1.5 kHz / above 2 kHz |
|---|---|---|---|---|---|
| 08 (stereo, equal channels) | 286 s | 19.3 ms | 19 | 17 | 18.8 / 18.9 ms |
| 44 | 25 s | 76.8 ms | 19 | 4 | 76.9 / 76.6 ms |
| 45 | 1 462 s | 74.5 ms, −9.5 ms per 1 000 s | 15 | 24 | 71.0 / 69.7 ms (whole clip) |
| 46 | 19 s | not measured | | 0 | |
| 47 | 17 s | not measured | | 0 | |
| 48 | 504 s | 52.4 ms | 14 | 7 | 53.1 / 53.5 ms |
| 59 | 8 s | 64.0 ms | 59 | 2 | 63.9 / 64.0 ms |
| 60 | 6 s | 66.8 ms | 57 | 1 | 66.7 / 66.7 ms |
| 61 | 9 s | 69.8 ms | 48 | 1 | 69.7 / 69.8 ms |
| 62 | 5 s | 73.2 ms | 63 | 1 | 73.2 / 73.2 ms |
| 63 | 9 s | 76.1 ms | 57 | 2 | 76.0 / 76.1 ms |
| the 52 without a microphone | 0.4 to 373 s | 42.7 ms, every one | 64 to 72 | | |

- The last column is the check: the same measure on two ranges of frequencies that share nothing. A second
  method that uses only when the loudness rises, and no phase, gives 20, 77, 64, 66, 70, 73 and 76 ms for
  clips 08, 44 and 59 to 63. It is too weak for the noisy 45 and 48, which rest on their windows agreeing.
- Clips 46 and 47 have no window above strength 5: the two recordings share no sound that can be found.
- The clip of one microphone against the WAV of another recording, 238 pairs, was never called measured.
- **When it cannot tell, the offset is 70 ms**, about the middle of the mono clips. It is at most 18 ms from
  any of them, short enough for speech to be heard as one sound. It would be 51 ms wrong for clip 08.
- **Within a clip** the offset moves for two reasons. Distance: sound takes 1 ms for 34 cm, so windows of the
  same clip differ by a few milliseconds as people move or someone else speaks; the median is kept. Drift:
  clip 45 goes from 74.5 to about 61 ms over its 24 minutes, and its thirds measured alone give 74.6, 66.9
  and 65.4 ms. A steady change is followed when at least 10 windows over 2 minutes or more show it at more
  than three times their scatter. Clip 48 (8 minutes) has too few usable windows to show one: its halves
  give 53.5 and 51.3 ms.

**The mix.** The microphone stays where the clip has it, and the camera's sound is moved onto it (and
stretched by the drift), whatever the volumes. With both volumes up, a limiter holds the peaks at −1 dB,
which leaves room for what AAC adds; with one at zero, the other comes out sample for sample. FFmpeg's own
mono to stereo conversion is 3 dB quieter, so the filter copies the channel instead. Passed through the mix
and measured again, the nine measured clips have 0.0 to 0.1 ms between the two sounds.

The offset is measured the first time something asks for it and kept with the clip's saved edits
(`EditStore.audioOffset`), so the window can play both sounds without measuring again. An export reads the same
value, and its description file has it, with whether it was measured or is the fallback. The export writes the
whole mix as 24-bit PCM and cuts after that: a compressed file's sound is encoded once, to AAC-LC 256k, and with
compression off it stays PCM. With Microphone at 100 % and Camera at 0 % the clip's own sound is copied.

**The camera's sound is added at 35 %**, with the microphone at 100 %, unless the user chooses a volume
(`Edits.addedCameraVolume`).

### Cameras as sources

| | Sony ZV-E10 | DJI Pocket 3 |
|---|---|---|
| Shows up as | a disk (exFAT) plus Sony's small read-only `PMHOME` | a disk (exFAT) |
| Clips | `PRIVATE/M4ROOT/CLIP/<name>.MP4` + `<name>M01.XML` | `DCIM/DJI_001/DJI_<date><time>_<n>_D.MP4` + `.WAV` + `.LRF` |
| Also there | thumbnails in `M4ROOT/THMBNL`, photos in `DCIM` | `.LRF` = a 720p copy of the clip; thumbnails in `MISC/THM` |
| Video | H.264 8-bit 4:2:0, Full HD 50 Mb/s or 4K 100 Mb/s | H.264 8-bit 2688 × 1512, about 50 Mb/s |
| Audio | PCM 16-bit stereo | AAC, mono with an external microphone (once as stereo with equal channels), stereo without |
| Camera named in | the sidecar XML (`Device modelName`) | the clip's `djmd` track |
| Read speed by cable | 42 MB/s | 37 MB/s (the camera's port is USB 2) |

- A card in a reader looks the same as the camera by cable.
- macOS does not mount a camera's disk while the Mac is locked.
- macOS itself adds a hidden `.fseventsd` folder to a card when it mounts it. Steady adds nothing.
- Other cameras (DJI Osmo Nano, Osmo 360, anything else) are sources for trimming and compression; their
  folder layouts were not read.

### Playing a clip in the window

- The player gets a clip's bytes, and its WAV's, from `ClipReader`, never the address of a file on a card. It keeps in memory all
  it is given, so it gets at most 16 MB at a time: a 1.5 GB clip takes 140 MB, and took 1.9 GB when handed over whole.
- The Pocket 3's two recordings are two tracks of one composition, the camera's moved and stretched as in the exported mix. The
  camera does not declare the start delay of its AAC: the system's player guesses 2112 samples and leaves them out, FFmpeg plays
  them. The live mix puts them back, and is then the exported one sample for sample, except for the export's limiter.
- The stabilized preview is a second, silent player that follows the first one's clock; they stay within 0.1 ms.
- Before an export only the most a compressed file can take is known (the ceiling for the part kept, plus sound). The window says that.

## Consequences

- Steady depends on two programs it does not control. Each run's result is checked (the file exists, has
  the expected duration and streams), and a new Gyroflow version is accepted only after
  `scripts/levels-check.sh` passes.
- A stabilized clip is encoded twice (Gyroflow at a high bitrate, then the compression), and a clip that meets its
  ceiling is started once more. Compressing takes less than the clip's duration; stabilizing a 4K clip as well takes
  almost twice its duration.

- The licence of Steady's own code is not bound by Gyroflow's, since Gyroflow runs as a separate program.
