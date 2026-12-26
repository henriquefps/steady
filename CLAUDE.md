# Steady: notes for agents

A macOS app that treats video clips (trim, stabilize, audio mix, compress, export). Read
`docs/product.md` (what it is, how the owner works with it, the rules that never bend),
`docs/adr/0001-engine.md` (Gyroflow and FFmpeg as programs, with everything measured before the first line
of code) and `docs/design/` (the approved sketch of the screens) before anything else.

## Commands

- **Verify: `scripts/verify.sh`** builds everything, runs every test, and ends with the list of tests this
  machine could not run and why. CI runs the same command on every pull request. On the owner's Mac run it
  with the real clips and under the shared lock (one heavy job at a time):
  `STEADY_CLIPS_DIR=<folder> lockf -k /tmp/steady-heavy.lock scripts/verify.sh`
- CI (GitHub's `macos-26` runner, Homebrew's FFmpeg) covers everything on generated clips, compression with
  `hevc_videotoolbox` and VMAF and the real `steady` binary included. Only the owner's Mac covers what needs
  Gyroflow or real clips: stabilization (levels, sound, cut, level horizon), a real Pocket 3 clip, and the
  already-compressed clip. The size and speed numbers in ADR 0001 are measured by hand, by no test.
- `scripts/levels-check.sh [path to gyroflow]`: passes grey bars with known levels through Gyroflow's
  exports and prints the levels before and after. Run it before accepting a new Gyroflow version.
- Real clips for tests are private and live outside the repository, in the folder named by
  `STEADY_CLIPS_DIR` (on the owner's Mac: `/Volumes/StorageExtension/steady-test/fixtures`, with `sony/`
  (one Full HD and one 4K ZV-E10 clip with their XML), `pocket3/` (one clip recorded with an external
  microphone, with its WAV) and `already-compressed/`). Tests that need them are skipped, and say so, when
  the variable is not set. Everything else uses clips made on the spot with FFmpeg (`testsrc2`,
  `smptebars`, `sine`).

## Rules

- **Never write to a camera or card**: no file, no rename, no delete, no project or cache next to a clip.
  Every tool's output and every saved edit goes to the Mac. Tools run through `Tools.run`, where the system lets
  them write only in the work folder. A test checks that a card's file system is the same after every kind of export.
- **Never change or delete an original.** An export is a new file in another folder; a failed or
  cancelled export leaves no half-written file with the final name.
- **Never commit a real clip, a frame of one, or anything read from the owner's cards** (names of places,
  serial numbers, GPS). Screenshots in the repository use generated clips.
- **Gyroflow and FFmpeg are run as programs**, never linked. Check each run's result (the file exists,
  its duration and streams are the expected ones) before calling a step done. Use Gyroflow's HEVC export;
  its hardware ProRes export changes the picture's levels (ADR 0001).
- **No colour treatment**, by the owner's decision: no LUTs, no conversion of log or HLG profiles. A
  clip's colour labels go through unchanged.
- **The engine is tested without the window**, through its public entrance, on generated clips. A bug fix
  gets one test that fails before the fix and passes after.
- **UI follows the `hfps-kit` skill's macOS guide** (graphite palette, Inter, Phosphor icons, one accent, light and
  dark) and its "Show before you write": a screen shows state and choices, with very little text. Native
  controls stay native.
- **No hard-coded UI strings**: English and Brazilian Portuguese from the start.
- **One heavy job at a time** on the owner's Mac (an encode, a VMAF measure, a build): it is his daily
  desktop.
- Releases, installs outside the build folder and anything signed with the owner's Apple account need
  his OK each time. Signing with his account runs in the Mac's own Terminal, by him.
- Code, identifiers, comments and documents in English. Credentials live in `skv`, never in the repository.
- The owner has a private plan for this product. This repository holds what builders need; nothing from
  the private plan is copied here beyond that.
