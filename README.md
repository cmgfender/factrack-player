# Factrack Player

A barebones player for Apple TV whose whole point is **Factrack**: trivia notes that pop up while you watch,
each with its proof. It's a proof of concept for the [Factrack format](https://github.com/cmgfender/factrack), not a
replacement for the Plex app. Android comes later. The finished Apple TV app is [Factrack](https://charleschuckcharlie.com/factrack).

It also contains **Factrack for Swift**, a small library any iOS, tvOS or macOS player can add in a few lines.

## What it does

- **Where is your media?** comes first. Pick one place (one at a time; switching forgets the old one):

  | Place | Sign-in | Status |
  | --- | --- | --- |
  | Plex | A 4-letter code you enter at plex.tv/link | Recommended |
  | Jellyfin | Its address, then a Quick Connect code or your password | Experimental |
  | Emby | Its address, then your user name and password | Experimental |
  | Media folders | Your Factrack server's address; it finds the titles and plays the files on your network | Experimental |

- **Browse** your movie and TV libraries, and **play** (direct play for MP4/MOV, otherwise the server remuxes to
  HLS). The screens are the same whichever place you picked.
- **Trivia overlay**: the current note appears top-right, away from dialogue subtitles. Swipe down during playback
  for the **Trivia** panel with the note's source, the exact quote and a QR code to open the link on your phone.
  The transport bar's trivia menu switches Off / Light / Medium / Heavy on the fly.
- Each title's page lists every note with its proof, and says where the notes came from and whether they were fitted
  to your file.

Where notes come from, in order:

1. **Your Factrack server**, if you set its address in Settings. It returns notes already fitted to the exact file
   (`GET /api/v1/plex/{ratingKey}/notes`).
2. **The community tracks** (`raw.githubusercontent.com/cmgfender/factrack/dist`), fitted on the Apple TV using the
   file's own text subtitles from Plex, Jellyfin or Emby when it has some.
3. **A sample built into the app** (The Shawshank Redemption, `tt0111161`), used only when the community files
   can't be reached.

There's also a **demo** (Settings, or the sign-in screen) that plays a 75-second scene from Night of the Living Dead
(1968, public domain) with five AI-written notes, so the overlay can be tried without a media server. The clip ships in
the package (`Sources/FactrackMedia/Resources/demo.mp4`), cut from the 1080p copy on archive.org
(`Night.Of.The.Living.Dead_1080p`).

## Try it on your Mac in one command (no Xcode needed)

The player also runs as a Mac app, built with just Apple's Command Line Tools (`xcode-select --install`):

```bash
gh repo clone cmgfender/factrack-player && cd factrack-player
swift run FactrackMac
```

Sign in with the code at plex.tv/link, pick a movie, press Play: notes pop up top-right in the player window, and
clicking one shows its proof. "Play the demo" works without a media server. The trivia amount is in the toolbar; Factrack server
and community settings are under Factrack Player, Settings (⌘,).

## Try the Apple TV version on your Mac (needs Xcode)

You need Xcode 16 or newer and Homebrew.

```bash
gh repo clone cmgfender/factrack-player && cd factrack-player
scripts/run-on-mac.sh --demo   # the overlay on the demo clip, no media server needed
scripts/run-on-mac.sh          # the real app: say where your media is, browse, play
```

It builds the app, opens the Apple TV simulator and launches it. In the simulator, the arrow keys move, Return
selects and Esc is the Menu button (or use Window, Show Apple TV Remote; swipe down there for the proof panel).

## Run it on your Apple TV

Run `scripts/run-on-mac.sh` once (it generates `App/FactrackPlayer.xcodeproj`), then `open App/FactrackPlayer.xcodeproj`.
In Xcode: select the FactrackPlayer target, Signing & Capabilities, pick your Team (a free Apple ID works). Pair your
Apple TV (Window, Devices and Simulators; on the Apple TV: Settings, Remotes and Devices, Remote App and Devices),
choose it as the run destination and press Run.

## Add Factrack to your own player

Factrack is an open standard: any player can show the notes, with or without a Factrack server. The Swift library
is a few lines either way (the same API exists in the Python, JavaScript and Dart libraries).

```swift
// Package.swift
.package(url: "https://github.com/cmgfender/factrack-player", branch: "main")   // product "Factrack"
```

**Without a server** (community notes, lined up on the device):

```swift
import Factrack

let trivia = try await FactrackSession.load(WhatsPlaying(imdb: "tt0111161"), source: .community)

// Give it this copy's dialogue subtitles, SRT or WebVTT, whenever you have them: a whole file once,
// or piece by piece as a stream delivers them. Notes line up with your copy as the dialogue arrives.
trivia?.addSubtitles(subtitleText)

// Show the note on screen.
let watcher = FactrackPlaybackObserver(player: avPlayer, track: trivia!.track) { note in overlay.show(note) }
trivia?.onChange = { track in Task { @MainActor in watcher.track = track } }
```

A film with more than one cut (a director's cut and a theatrical cut, say) is timed on one of them. Tell the
session which cut you're playing and how long it runs, and until its dialogue arrives the notes move to that cut
and hide in scenes it doesn't have (SPEC 6.7):

```swift
var what = WhatsPlaying(imdb: "tt0320661")
what.edition = plexItem.editionTitle   // "Director's Cut", or nil
what.durationMs = plexItem.duration
let trivia = try await FactrackSession.load(what, source: .community)
```

If your subtitles only exist inside an HLS stream (Plex does this for subtitles embedded in the file),
`HLSSubtitleFeed(master: streamURL).start { cues in trivia?.addCues(cues) }` reads them as they're made.

**With a Factrack server** (it fits notes to the exact file it knows):

```swift
let source = FactrackSource(mode: .both, server: URL(string: "http://my-server:8642"))
let trivia = try await FactrackSession.load(WhatsPlaying(imdb: "tt0111161", plexRatingKey: key), source: source)
// .server: only the server. .both: the server, then the community. Same session API either way.
```

Lower-level pieces, when you want them: `FactrackClient().track(...)` / `.bundle(...)`,
`Factrack.compile(bundle, set:level:lang:)`, `Factrack.sync(track, cues:)`, `Factrack.parseSubtitles(text)`,
`Factrack.toSRT(track)` and `Factrack.toCombinedSRT(track, dialogue:)`.

**Quality tiers** (SPEC 3.8): a repository grades each title Bronze, Silver, Gold or Platinum per language.
`FactrackClient().quality(imdb:season:episode:)` reads them (`["en": Quality]`, empty when it isn't graded) and a
server's `quality(imdb:season:episode:)` gives each repository it reads. `Tier.name` and `.meaning`, and each
`Quality.Need.explanation`, are worded as on the server's pages. Show a medal only beside a repository's own notes,
never on merged or the viewer's own notes, and for a show only per episode.

AI-written notes that no person has checked must say so (SPEC 5). `Factrack.unchecked(note)` tells you which ones;
show `Factrack.uncheckedLabel` ("AI, not checked") on them and `Factrack.uncheckedWarning` next to their proof,
translated for your viewers. The subtitle writers add the label for you (pass `uncheckedLabel:` to translate it).

The library follows the [Factrack spec](https://github.com/cmgfender/factrack/blob/main/SPEC.md) and passes its shared
conformance files for fitting (sync, live sessions, HLS timestamp maps) and most of the picking and rendering ones
(`Tests/FactrackTests/vectors`, refreshed with `scripts/update-vectors.sh`; the few not ported yet are listed in
`ConformanceTests.swift`). Run `swift test`.

**Your own player's media** (Swift): the `FactrackMedia` product puts Plex, Jellyfin, Emby and a Factrack server's
media folders behind one `MediaLibrary` protocol (sections, items, children, search, images, playback, subtitles), and
`TriviaLoader.load(item:library:app:)` finds the notes for any of them. For a file you play yourself,
`Factrack.identify(path:nfo:showNfo:)` works out which title it is (SPEC Appendix D) and
`Factrack.fileHash(url)` gives its OpenSubtitles hash; a Factrack server's `match(name:hash:size:)` does both
server-side. `FactrackPlex` is the old name of `FactrackMedia` and still works.

**A second screen** (a phone showing the facts for whatever another app plays): read the sessions, pick one, and
let a `Follower` keep the clock (SPEC 10.1, 10.2).

```swift
let ages = SessionAges()
let follower = Follower(notes: track.notes)      // fitted notes for the session's item
// Every 2 seconds while open: from a Factrack server (`server.nowPlaying(token:)`, already aged), or straight
// from the media server:
let sessions = ages.update(try await plex.nowPlaying())   // or jellyfin.nowPlaying()
if let s = Factrack.pickSession(sessions).session {
    let now = Int(Date().timeIntervalSince1970 * 1000)
    follower.report(at: now - (s.ageMs ?? 0), item: s.item, state: s.state, positionMs: s.positionMs, rate: s.rate ?? 1)
}
let view = follower.at(Int(Date().timeIntervalSince1970 * 1000))   // view.current is the note to show now
```

**How this player does it** (a full example): `Sources/FactrackMedia` asks Plex for an HLS stream that carries the
file's text subtitles (Plex only includes them while that subtitle track is selected on the file, so the player
selects it for the length of playback and puts the old choice back afterwards), then feeds them to the session.

## Project layout

| Path | What |
| --- | --- |
| `Sources/Factrack` | The Swift library (Foundation only) |
| `Sources/FactrackMedia` | Plex, Jellyfin, Emby and server media folders behind one `MediaLibrary`, and "find the trivia for this item", shared by both apps |
| `Sources/FactrackPlex` | The old name of FactrackMedia, kept so existing apps build unchanged |
| `Sources/FactrackMac` | The Mac app (`swift run FactrackMac`) |
| `Tests/FactrackTests` | Conformance tests against the shared vectors |
| `App/` | The tvOS app (`project.yml` is the XcodeGen spec) |
| `scripts/` | Simulator screenshots, vector refresh |

CI (GitHub Actions, macOS) runs the library tests, builds the app for the tvOS Simulator and takes screenshots.

## Known limits (it's a proof of concept)

- Tokens (Plex, Jellyfin, Emby) are kept in UserDefaults, not the Keychain.
- No watch-progress reporting, no resume, no subtitle or audio track picker.
- Jellyfin, Emby and media folders are experimental: not yet tried against every server version.
- Fitting on the Apple TV needs text (SRT) subtitles that the media server will hand out; image subtitles can't be read, and then
  notes play at the reference copy's times. A Factrack server fits them properly.

## License

MIT, like the [Factrack](https://github.com/cmgfender/factrack) libraries and [factrack-server](https://github.com/cmgfender/factrack-server). See [LICENSE](LICENSE).

Community notes shown by the sample are CC BY-SA 4.0 by Factrack contributors
([license](https://creativecommons.org/licenses/by-sa/4.0/)); an app built on this library must credit them the same
way (SPEC 13). The demo clip is from Night of the Living Dead (1968), which is in the public domain in the United
States.

Factrack is an independent project, not affiliated with or endorsed by Plex Inc. or Apple. Their names are used only
to say what Factrack works with.
