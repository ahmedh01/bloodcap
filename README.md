# BloodCap

Record it. Fix it. Post it.

<a href="https://evidence.cygnis.dev/bloodcap/bloodcap-trailer-github.mp4"><img src="docs/trailer.webp" width="100%" alt="Moments from the BloodCap trailer: recording a page about Jupiter, adding more clips, and rewinding to retake a mistake"></a>

**[▶ Watch the trailer with sound](https://evidence.cygnis.dev/bloodcap/bloodcap-trailer-github.mp4)** (40 seconds). Space imagery: NASA/JPL-Caltech.

A screen recorder and editor for macOS, written in [Blood](https://blood-lang.org). Pause and resume a
recording, and add another clip to the timeline whenever you like: at the end or right at the playhead.

![The BloodCap editor: a preview, a timeline with three clips and their zooms, and the Look tab](docs/editor.png)

## Download

**[Download BloodCap](https://github.com/ahmedh01/bloodcap/releases/latest)**: get the `.dmg`, open it, and drag
BloodCap to Applications. It needs a Mac with Apple Silicon and macOS 15 or later.

macOS asks for Screen Recording the first time you record; turn it on, then quit and open BloodCap again.

BloodCap keeps itself up to date: it downloads the new version, checks that the same maker signed it, and opens it when
you are not in the middle of something, or the next time you open BloodCap. To check now, choose Check for Updates in
the BloodCap menu. Settings has a switch to turn this off.

BloodCap is at an early stage, and so is Blood.

## Build it yourself

You need:

- a Mac with Apple Silicon and macOS 15 or later
- the Xcode command line tools: `xcode-select --install`
- Blood 0.0.23: see [how to install Blood](https://github.com/anomalyco/blood#get-started)

Then, in a copy of this repository:

```bash
scripts/install.sh && open /Applications/BloodCap.app
```

To update, run it again. An open BloodCap closes and opens again on the same project once it is idle; undo starts
afresh. If it is recording or exporting, the script waits for up to two minutes first. AI agents move on to the new
version without a new session.

A copy you build does not turn into the downloaded one: BloodCap only installs updates from the maker that signed it.

To try a build without installing it, run `scripts/bundle.sh`, which makes `build/BloodCap.app`.

A rebuild signed ad hoc makes macOS ask for its permissions again. To avoid that, set `SIGN_ID` to one of the names
from `security find-identity -v -p codesigning`. If BloodCap is switched on in System Settings but still asks, the entry
belongs to a copy with another signature: remove it from the list with the minus button and allow BloodCap again.

Projects live in `~/Movies/BloodCap`.

## Privacy

BloodCap has no account and no analytics, and does not upload your recordings. A signed copy asks GitHub for the
latest version when it starts and once a day while it is open; that request says nothing about you or your Mac beyond
what any visit to a website does. Turn off "Install new versions by itself" in Settings to stop it. Speech is turned into words on your
Mac. If you connect an AI agent, it can read your projects, including their words and pictures of the video, and
what it reads goes wherever that agent sends its data.

Showing the keys you press is off until you turn it on. BloodCap then keeps shortcuts with Command or Control, and
keys that type nothing: Return, Tab, Escape, arrows, Home, End, Page Up, Page Down and F1 to F12. Ordinary typing is
dropped at once and never saved, and nothing is noted while a password field has the keyboard. Keys are not noted
in recordings an agent starts.

## Editing

| Do | How |
| --- | --- |
| Record another clip | Record a clip, or Cmd-R. Choose the end or the playhead |
| Record from the menu bar | Click the drop: the screen, part of it, or a clip for the open project. It turns red while recording, and pauses and stops too |
| Close the window | BloodCap stays in the menu bar. Click the Dock icon to bring the window back, Cmd-Q to quit |
| Record part of the screen | Pick "Part of the screen", then drag a box. Lock it to 16:9, 9:16 or 1:1, or start from the last one. Return records, Escape goes back |
| Choose a microphone | Click its name in the record sheet. The bar next to it shows how loud it is. If the one you chose is not connected, the Mac's own choice is used and BloodCap says so |
| Show the keys you press | Turn on "Show shortcuts I press" in the record sheet. macOS asks for Input Monitoring the first time. Shortcuts, Return, Tab, Escape, arrows and the like show for about a second. Keys you press while BloodCap itself is in front are left out. In the Look tab, choose their size and place, or hide them |
| Notice a dead microphone | The recording panel says "No sound" after 5 seconds of nothing, or 15 once it has worked. The recording carries on |
| Get back a recording after a crash | Open the project; it offers what was saved. Up to the last 5 seconds can be missing |
| Use a recording again | Open the Clip tab. Recordings that are not on the timeline are listed at the bottom, also ones that undo dropped. + adds one to the end |
| Delete a recording or a project | The bin next to it. BloodCap asks first, then moves it to the Trash. The same goes for the bin on the recording panel |
| Pause and resume | The small panel at the right edge while recording. Drag it anywhere; it stays there next time |
| Pause, stop or redo from any app | Control-Option-Command-P pauses and resumes, Control-Option-Command-S stops, Control-Option-Command-R is Redo that. Only while recording |
| Redo that | Said it wrong? Press the round arrow. The recording pauses and goes back to before your last sentence, or 10 seconds if it hears no speech. A card winds back with a quiet tape sound, then plays the last few seconds you kept and shows the screen as it was. Drag the bar under the picture to choose the exact spot. Put the screen back, resume and say it again; or go back further, or "Never mind" to keep everything. The recording keeps the part left out: one undo in the editor brings it back |
| Reorder, trim | Drag a clip, or its edges |
| Split, zoom, delete | S, Z, Backspace |
| Crop | Click a clip, then Crop in the Clip tab. Drag the box or its handles, then Done or Return. "Show everything" takes the crop off. The recording itself keeps the whole picture |
| Edit several clips | Shift-click or Cmd-click them, or Cmd-A for all. Speed, volume, crop, duplicate and delete then work on all of them |
| Crop several clips | Select them, then Crop. "Use this crop on all clips" copies one clip's crop to the rest |
| Zoom into an area | Click a zoom and choose "An area", then drag the box. It works inside a crop too. "Follow mouse" goes back |
| Show only your camera | Split where it should start and end, click that clip and choose Full screen under Camera. Hidden leaves the camera out of that clip |
| Put words on the screen | Text, or T. Type them in the Clip tab and choose bottom, top or a full title. Put \*stars\* around words to colour them. Drag the words on the timeline to move them, or an edge to change how long they show |
| Talk over the video | Voice, or V. After the countdown the video plays silently from the playhead while you talk. Space or Done keeps it, Escape cancels. The video's own sound goes down while your voice plays; the Clip tab has a switch for that. Drag the voice to move it, or an edge to trim it. It stays with its moment when you cut or move clips |
| Freeze the picture | Freeze, or F. The picture at the playhead holds for two seconds without sound, then the video carries on. Drag an edge of the frozen clip, or use the dial in the Clip tab, to change how long |
| Play | Space |
| Change the settings | The gear, or Cmd-comma: the countdown, automatic zooms, the tape sound, what agents may do, how new projects look and the size of exported movies |
| Undo, redo, duplicate | Cmd-Z, Shift-Cmd-Z, Cmd-D |
| Cut by word | Words tab: Transcribe, click the first and last word, Cut |
| Shorts and reels | 9:16, then Fill and follow in Look |
| Export several shapes | Pick them in the export sheet. Each becomes its own movie. The shape you are editing looks as it does in the editor; tall and square ones can follow the mouse or show all |
| Find an exported movie | Click the "Exported to" message, or "Show the last export" in the export sheet. Finder opens with it selected |

## Agents

```bash
claude mcp add bloodcap -- /Applications/BloodCap.app/Contents/MacOS/bloodcap mcp
```

Any MCP client that runs a command works the same way. Then ask things like "cut the pauses, zoom in where I
click and export it for reels". Agents use the same edits as the window; open projects update live and Cmd-Z
undoes an agent's edit. Agents can record only while the app is open and "Let AI agents start and stop
recordings" is on in Settings. It is off to begin with, and every recording starts with a countdown
you can cancel. They can record part of a display by giving its position and size.

An agent can also make a whole walkthrough: ask for one, and say which app or page it should show. It records with
a mouse it moves itself, so yours stays free and out of the picture, then cuts the waits, zooms in and puts
words on the screen.

It can also make one video from several projects: "put the login demo at the start of the tour". The clips come with
their zooms, words and voices, and the other project stays as it is.

It can put a narration from a sound file over the video too, at the second you want.

## Code

- `core/` project model, motion maths, storage. Pure Blood, tested.
- `app/` the windows. `state.blood` decides, `draw.blood` and `sheets.blood` draw, `run.blood` does the work.
- `agent/` the MCP server, and the inbox it uses to reach the open app.
- `native/` the calls into ScreenCaptureKit, AVFoundation, Core Image and Speech.

## Contributing

Bug reports, ideas and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to run the tests and
send a change. To report a security problem, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
