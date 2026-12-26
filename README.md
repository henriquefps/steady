# Steady

Steady treats video clips on a Mac. Connect a camera or its card, go through the clips, and export them
to a folder: trimmed, stabilized, with their audio mixed, and compressed.

It is not a video editor. It does not join clips, and has no music, text, transitions or colour
treatment.

| Tool | What it does |
|---|---|
| Trim | Keeps the part of a clip between two handles |
| Stabilize | [Gyroflow](https://gyroflow.xyz)'s automatic stabilization, from the camera's own motion data |
| Audio mix | Mixes a DJI Pocket 3's external microphone with the camera's own sound |
| Compress | Re-encodes any video to HEVC at a measured quality (VMAF 93), usually 60 to 90 % smaller |
| Export | One clip or a whole selection, to the folder you choose |

Steady only reads from a camera or card, and never changes or deletes an original.

## Status

In development. Nothing to install yet. The product is defined in [`docs/product.md`](docs/product.md),
the engine in [`docs/adr/0001-engine.md`](docs/adr/0001-engine.md), and the first screens are sketched in
[`docs/design/`](docs/design/).

## Requirements

A Mac with Apple silicon, [Gyroflow](https://gyroflow.xyz) and FFmpeg.

## License

[AGPL-3.0-or-later](LICENSE). Gyroflow (GPL-3.0) and FFmpeg run as separate programs and keep their own
licences.
