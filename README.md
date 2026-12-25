# BloodCap

Capture now. Add more later.

A screen recorder and editor for macOS, written in [Blood](https://blood-lang.org). Pause and resume a
recording, and add another clip to the timeline whenever you like: at the end or right at the playhead.

## Build and open

```bash
scripts/install.sh && open /Applications/BloodCap.app
```

To try a build without installing it, run `scripts/bundle.sh`, which makes `build/BloodCap.app`.

Needs Blood 0.0.23 and the Xcode command line tools. macOS asks for Screen Recording the first time you
record; turn it on, then quit and open BloodCap again. A rebuild signed ad hoc makes macOS ask again. To
avoid that, set `SIGN_ID` to one of the names from `security find-identity -v -p codesigning`.

Projects live in `~/Movies/BloodCap`.

## Editing

| Do | How |
| --- | --- |
| Record another clip | Record a clip, or Cmd-R. Choose the end or the playhead |
| Record from the menu bar | Click the drop: the screen, part of it, or a clip for the open project. It turns red while recording, and pauses and stops too |
| Close the window | BloodCap stays in the menu bar. Click the Dock icon to bring the window back, Cmd-Q to quit |
| Record part of the screen | Pick "Part of the screen", then drag a box. Lock it to 16:9, 9:16 or 1:1, or start from the last one. Return records, Escape goes back |
| Choose a microphone | Click its name in the record sheet. The bar next to it shows how loud it is. If the one you chose is not connected, the Mac's own choice is used and BloodCap says so |
| Notice a dead microphone | The recording panel says "No sound" after 5 seconds of nothing, or 15 once it has worked. The recording carries on |
| Get back a recording after a crash | Open the project; it offers what was saved. Up to the last 5 seconds can be missing |
| Use a recording again | Open the Clip tab. Recordings that are not on the timeline are listed at the bottom, also ones that undo dropped. + adds one to the end |
| Delete a recording or a project | The bin next to it. BloodCap asks first, then moves it to the Trash. The same goes for the bin on the recording panel |
| Pause and resume | The small panel at the right edge while recording. Drag it anywhere; it stays there next time |
| Pause, stop or redo from any app | Control-Option-Command-P pauses and resumes, Control-Option-Command-S stops, Control-Option-Command-R is Redo that. Only while recording |
| Redo that | Said it wrong? Press the round arrow. The recording pauses and goes back to before your last sentence, or 10 seconds if it hears no speech. A card plays the last few seconds you kept and shows the screen as it was. Drag the bar under the picture to choose the exact spot. Put the screen back, resume and say it again; or go back further, or "Never mind" to keep everything. The recording keeps the part left out: one undo in the editor brings it back |
| Reorder, trim | Drag a clip, or its edges |
| Split, zoom, delete | S, Z, Backspace |
| Put words on the screen | Text, or T. Type them in the Clip tab and choose bottom, top or a full title. Put \*stars\* around words to colour them. Drag the words on the timeline to move them, or an edge to change how long they show |
| Play | Space |
| Undo, redo, duplicate | Cmd-Z, Shift-Cmd-Z, Cmd-D |
| Cut by word | Words tab: Transcribe, click the first and last word, Cut |
| Shorts and reels | 9:16, then Fill and follow in Look |
| Export several shapes | Pick them in the export sheet. Each becomes its own movie. The shape you are editing looks as it does in the editor; tall and square ones can follow the pointer or show all |
| Find an exported movie | Click the "Exported to" message, or "Show the last export" in the export sheet. Finder opens with it selected |

## Agents

```bash
claude mcp add bloodcap -- /Applications/BloodCap.app/Contents/MacOS/bloodcap mcp
```

Any MCP client that runs a command works the same way. Then ask things like "cut the pauses, zoom in where I
click and export it for reels". Agents use the same edits as the window; open projects update live and Cmd-Z
undoes an agent's edit. Agents can record only while the app is open and "Let AI agents start and stop
recordings" is on in the record sheet. It is off to begin with, and every recording starts with a countdown
you can cancel. They can record part of a display by giving its position and size.

An agent can also make a whole walkthrough: ask for one, and say which app or page it should show. It records with
a mouse it moves itself, so yours stays free and out of the picture, then cuts the waits, zooms in and puts
words on the screen.

## Code

- `core/` project model, motion maths, storage. Pure Blood, tested.
- `app/` the windows. `state.blood` decides, `draw.blood` and `sheets.blood` draw, `run.blood` does the work.
- `agent/` the MCP server, and the inbox it uses to reach the open app.
- `native/` the calls into ScreenCaptureKit, AVFoundation, Core Image and Speech.

```bash
blood test
```

```bash
scripts/check.sh
```

The second one records, edits, plays and exports for real, using a made-up picture in place of the screen.
