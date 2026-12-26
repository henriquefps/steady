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
- **FFmpeg** (with `hevc_videotoolbox` and `libvmaf`) for trimming, the audio mix, compression and the
  quality measurement.

Both are installed on the Mac, not shipped with Steady. Each program (`ffmpeg`, `ffprobe`, `gyroflow`) is
looked for at the path the user set, then in `/Applications/Gyroflow.app`, `~/.local/bin`,
`/opt/homebrew/bin` and `/usr/local/bin`, since an app started from Finder does not get the shell's PATH. An
FFmpeg without `libvmaf` or `hevc_videotoolbox` does not count as found. A missing tool is reported as such,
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
- Asked to export a project (`--export-project`), Gyroflow writes it next to the source clip. A render
  does not. Steady never asks for a project next to a source on a card.
- It leaves the transfer label out of its HEVC file unless told (`'encoder_options': '-color_trc bt709'`).
- A clip without motion data is rendered unchanged, with exit code 0. `--export-metadata 2:<file>` tells in
  0.3 s whether there is any, so Steady asks before it stabilizes.
- `trim_ranges_ms` in a preset cuts while rendering; the frame at its end is included. Steady puts cuts on
  frame boundaries, so Gyroflow's picture and FFmpeg's sound have the same length.
- The stabilized file's video comes from Gyroflow; its audio is taken from the original, so the Sony's
  PCM sound is encoded once.
- The DJI Pocket 3 has a gimbal; its clips are not stabilized.

### Compression

The recipe, the same in spirit as hoard-server's (hoard ADR 0025):

- HEVC, `hvc1` tag; a 10-bit source stays 10-bit; the picture's colour labels are carried over unchanged.
- Constant quality with `hevc_videotoolbox`: start at `-q:v 60`, measure VMAF against the source, and raise
  the quality by 5 until **VMAF reaches 93** (stop at 75).
- For a clip longer than 10 s, five pieces of 1 s first rule out the steps more than a point short of 93,
  then the whole clip is encoded. The result is judged on all of a clip up to 15 s, and on five pieces of 2 s of a longer one; if it falls
  short, the whole clip is encoded again at the next step.
- Audio is copied, except PCM and mixed audio, which become AAC-LC 256k.
- The original's date, place, camera and other tags are written as QuickTime keys, the camera as
  `com.apple.quicktime.make` and `.model`, which hoard-server reads. Steady writes the keys itself: FFmpeg's
  `use_metadata_tags` also writes a second copy of the date, and readers then see "date;date". The file's
  modification date is the original's.
- The marker is one of those keys: `dev.hfps.hoard.compressed` = `v1, hevc-vt<q>, <yyyy-MM-dd>`, so
  hoard-server never compresses the file again.
- **Skip** a video that is already below the recipe: one that carries the marker, or an HEVC or AV1
  stream under 0.15 bits per pixel, or one whose result is not at least 20 % smaller (the output is then
  discarded). Steady says which and why. A clip that is also cut, stabilized or mixed is always exported.

With compression off the file is a `.mov` for further editing: the picture and sound as recorded, Gyroflow's
150 Mb/s picture when stabilized, or HEVC at `-q:v 85` when only cut (a cut on any frame needs a new encode).

Measured on the owner's clips:

| Clips | Before | After | Saved | VMAF | Encode time |
|---|---|---|---|---|---|
| 7 × Full HD, H.264 50 Mb/s | 1 652 MB | 150 MB | 90.9 % (80 to 97 per clip) | 95 to 99 at q 60 | 64 s for 266 s |
| 7 × 4K, H.264 100 Mb/s | 1 956 MB | 658 MB | 66.3 % (59 to 90 per clip) | 93.5 to 95 at q 65 to 70 | 86 s for 163 s |
| 1 × Pocket 3 2.7K, H.264 44 Mb/s | 52 MB | 5.3 MB | 90 % | 93.4 at q 60 | 2.7 s for 9 s |

VMAF used the default model, made for Full HD viewing, which is strict with 4K. Whether 4K clips should be
judged with the 4K model is open; it would let them compress further. One 4K clip of 12 s (151 MB), both ways:

| Quality | Size | Saved | Default model | 4K model (`vmaf_4k_v0.6.1`) |
|---|---|---|---|---|
| q 60 | 10.1 MB | 93.3 % | 87.6 | 92.5 |
| q 65 | 18.3 MB | 87.9 % | 89.8 | **94.0**: the 4K model stops here |
| q 70 | 59.3 MB | 60.7 % | **93.1**: the default model stops here | 95.9 |

The model is chosen in one place, `Compression.vmafModel`.

VMAF on five pieces of 2 s against VMAF on the whole clip (nine clips from both cameras, 16 to 373 s): the
largest difference was 0.7, and most were under 0.4.

### Audio of the DJI Pocket 3

- The camera writes a `.WAV` next to every clip, with the same name: its own microphones, stereo, 48 kHz
  16-bit PCM. With an external microphone connected, the clip's own audio is the microphone (mono AAC)
  and the WAV is the camera's sound. Without one, both hold the camera's sound, and there is nothing to
  mix.
- The two recordings are **not aligned**: the microphone's sound is 60 to 76 ms later than the camera's
  (about 43 ms of that offset is in every clip, microphone or not). Mixed without aligning, they echo.
- A plain cross-correlation of the two signals found the offset only roughly (similarity 0.5, since the
  two microphones hear differently). The app needs a sturdier measure, and a mix the owner hears no echo
  in is the test.

### Cameras as sources

| | Sony ZV-E10 | DJI Pocket 3 |
|---|---|---|
| Shows up as | a disk (exFAT) plus Sony's small read-only `PMHOME` | a disk (exFAT) |
| Clips | `PRIVATE/M4ROOT/CLIP/<name>.MP4` + `<name>M01.XML` | `DCIM/DJI_001/DJI_<date><time>_<n>_D.MP4` + `.WAV` + `.LRF` |
| Also there | thumbnails in `M4ROOT/THMBNL`, photos in `DCIM` | `.LRF` = a 720p copy of the clip; thumbnails in `MISC/THM` |
| Video | H.264 8-bit 4:2:0, Full HD 50 Mb/s or 4K 100 Mb/s | H.264 8-bit 2688 × 1512, about 50 Mb/s |
| Audio | PCM 16-bit stereo | AAC, mono with an external microphone, stereo without |
| Camera named in | the sidecar XML (`Device modelName`) | the clip's `djmd` track |
| Read speed by cable | 42 MB/s | 37 MB/s (the camera's port is USB 2) |

- A card in a reader looks the same as the camera by cable.
- macOS does not mount a camera's disk while the Mac is locked.
- macOS itself adds a hidden `.fseventsd` folder to a card when it mounts it. Steady adds nothing.
- Other cameras (DJI Osmo Nano, Osmo 360, anything else) are sources for trimming and compression; their
  folder layouts were not read.

## Consequences

- Steady depends on two programs it does not control. Each run's result is checked (the file exists, has
  the expected duration and streams), and a new Gyroflow version is accepted only after
  `scripts/levels-check.sh` passes.
- A stabilized clip is encoded twice (Gyroflow at a high bitrate, then the compression), and each quality step
  tried costs an encode and a measurement. Full HD stays faster than real time; a short 4K clip does not. Whole
  exports, on the test machine:

| Clip | Export | Time | Saved | VMAF |
|---|---|---|---|---|
| Full HD, 8.5 s, 58.7 MB | compress | 3.3 s | 90.1 % | 97.7 at q 60 |
| Full HD, 8.5 s, 58.7 MB | stabilize, compress | 8.2 s | 90.3 % | 98.9 at q 60 |
| 4K, 12 s, 151 MB | compress | 48 s | 60.7 % | 93.1 at q 70 |
| 4K, 12 s, 151 MB | stabilize, compress | 60 s | 45.7 % | 94.0 at q 75 |
| 4K, 96 s, 1.2 GB, read by cable | compress | 91 s | 59 % | 94.2 on samples |
- The licence of Steady's own code is not bound by Gyroflow's, since Gyroflow runs as a separate program.
