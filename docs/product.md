# Steady: product definition

Steady treats video clips on a Mac: it reads them from a camera or its card, lets the owner trim them,
stabilizes them, mixes their audio, compresses them and exports them to a folder. It is not a video
editor: it does not join clips, does not change their format (a vertical clip stays vertical, a horizontal
one horizontal), and has no music, text, transitions or colour treatment. The picture's
colour is left as recorded.

## Who it is for

The owner records with a Sony ZV-E10 and DJI cameras (Pocket 3, Osmo Nano, Osmo 360) in their normal
colour profiles. After a day of recording he connects the cameras, goes through the clips, and wants a
folder of treated clips at the end, for posting or for a separate editing step done by someone else
(a person or an agent). Steady is the tools for that preparation.

## How he works with it

1. He connects a camera by USB, or puts its card in a reader. The camera appears in the sidebar. A folder
   on the Mac can be opened the same way.
2. He sees the camera's clips as a grid, newest first.
3. He opens a clip and edits it: a cut at the start, a cut at the end, stabilization on or off, the audio
   mix. **Every edit is saved in the clip as it is made.** There is no save button. He moves to the
   previous or next clip and continues.
4. When he is done, he selects clips in the grid and exports them all at once to a folder he chooses.
   Each clip goes out with its own saved edits; clips he did not open take the settings of the selection
   bar.
5. A queue shows the progress. The grid marks which clips are edited and which are exported.

## The tools

| Tool | What it does | Applies to |
|---|---|---|
| Sources | Lists the clips of a connected camera, a card, or a folder | everything |
| Trim | Keeps the part between two handles on a strip of the clip's frames | every clip |
| Stabilize | Gyroflow's automatic stabilization from the camera's motion data, with an optional level horizon | clips with motion data Gyroflow reads (Sony ZV-E10) |
| Audio mix | Two volumes, Microphone and Camera, when the clip has both recordings | DJI Pocket 3 clips recorded with an external microphone |
| Compress | Re-encodes to HEVC at one high quality, never above half the bitrate of an H.264 original ([ADR 0001](adr/0001-engine.md)) | **any video**, from any camera |
| Export | Writes the result to the chosen folder, with the original's date, place and camera | everything |

Compression is a tool of its own: a clip can be only compressed. **A selected clip always
ends up in the folder**: one that compressing would not make at least 20 % smaller is copied as it is, and Steady
says so. With compression off, the export is a high-quality
file meant to be edited further and compressed once, at the end of that edit.

Each exported clip gets a small description file next to it (source camera, duration, what was done), so
whoever edits next knows what each file is.

The `steady` command does the same without the window: it lists a camera or folder and exports clips, with
output a script or an agent can read. It uses saved edits only when told where they are.

## Rules that never bend

- **Steady only reads from a camera or card.** It never writes to it, renames on it or deletes from it.
  Saved edits live on the Mac.
- **An original is never changed or deleted.** An export is always a new file in another folder.
- **No colour treatment.** No LUTs, no conversion of log or HLG profiles.
- **Everything works for one clip and for many.**

## Screens

The first sketch, approved by the owner on 2026-12-26, is in [`design/`](design/): the wireframe spec
(`steady-mac.spec.json`), the editable Designer project, and one image per screen in `design/screens/`.
They show structure, not looks; the looks come from the `hfps-kit` skill's macOS guide.

| Screen | Image | What the drawing cannot show |
|---|---|---|
| No camera | `sem-camera` | The camera or card appears in the sidebar by itself when connected. While the Mac is locked a card does not mount: the screen says so instead of looking empty |
| Clips (Sony) | `clipes-sony` | Click selects, dragging selects several, double click opens the clip. "Edited" = the clip has saved edits not exported yet; "Exported" = it has gone out to a folder. The selection bar appears only with a selection, and shows only what applies to that camera. Its switches apply to clips without edits of their own |
| One clip (Sony) | `clipe-sony` | The strip shows the whole clip; the left handle sets the start, the right one the end; what is outside is dimmed and not exported; a click on the strip moves the video there; "Whole clip" undoes the cut. Holding O shows the original in place of the stabilized picture. Previous and Next (arrow keys) move between the clips the grid shows; Tab gives the arrow keys to a handle, which they move by a frame, or by a second with Shift. Compress says the most the file can take. Edits put back to what the selection bar gives leave the clip without edits of its own |
| Clips (Pocket 3) | `clipes-pocket-3` | No Stabilize. "Add the camera's sound" is available only for clips recorded with an external microphone, and adds it at 35 % |
| One clip (Pocket 3) | `clipe-pocket-3` | Both volumes are heard live while the clip plays. Without an external microphone in the clip the two controls are absent (there is one sound). A clip without edits has the camera at 0 %, as its export would; its speaker button adds it at 35 % |
| Queue | `fila` | One row per clip: what is being done, how much is left, and the size before and after when done. The queue continues with the window closed. An error stays on its row with a retry, and does not stop the others |

The interface is in English and Brazilian Portuguese; the sketch is in Portuguese.

## Later

An Android version, once the Mac app satisfies the owner. Slow motion from 60 or 120 fps clips.
