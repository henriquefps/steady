<img src="docs/img/icon.svg" width="96" alt="">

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
| Compress | Re-encodes any video to HEVC at one high quality, at most half the bitrate of an H.264 original |
| Export | One clip or a whole selection, to the folder you choose |

Steady only reads from a camera or card, and never changes or deletes an original.

## Status

In development. There is no app to install yet; the app, the engine and the `steady` command can be built. The app
lists cameras, exports a selection and shows the queue; trimming and the preview are in the engine and the command only.
The product is defined in [`docs/product.md`](docs/product.md), the engine in
[`docs/adr/0001-engine.md`](docs/adr/0001-engine.md), and the first screens are sketched in [`docs/design/`](docs/design/).

## Requirements

A Mac with Apple silicon and macOS 26, [Gyroflow](https://gyroflow.xyz) in Applications (only to stabilize),
and an FFmpeg with `hevc_videotoolbox` (`brew install ffmpeg`). Building needs Xcode 26,
and the app also XcodeGen (`brew install xcodegen`).

## Build and run

The app:

```sh
xcodegen generate
xcodebuild -project Steady.xcodeproj -scheme SteadyApp -configuration Release -derivedDataPath build/app build
open build/app/Build/Products/Release/Steady.app
```

The command:

```sh
swift build -c release
.build/release/steady tools                     # which programs were found, and what is missing
.build/release/steady cameras                   # the cameras and cards connected now
.build/release/steady list /Volumes/Untitled
.build/release/steady export /Volumes/Untitled --to ~/Movies/Day1 --stabilize
.build/release/steady export clip.MP4 --to ~/Movies/Day1 --start 2 --end 12.5 --no-compress --json
```

`--json` prints what a script or an agent needs; `steady help` lists every option. The command uses saved
edits only when `--edits <folder>` names where they are.

`scripts/verify.sh` builds everything and runs every test.

## License

[AGPL-3.0-or-later](LICENSE). Gyroflow (GPL-3.0) and FFmpeg run as separate programs and keep their own
licences.
