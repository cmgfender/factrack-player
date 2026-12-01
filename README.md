# Factrack Player

A barebones Plex player for Apple TV whose whole point is **Factrack**: trivia notes that pop up while you watch,
each with its proof. It's a proof of concept for the [Factrack format](https://github.com/cmgfender/factrack), not a
replacement for the Plex app. Android comes later.

It also contains **Factrack for Swift**, a small library any iOS, tvOS or macOS player can add in a few lines.

## What it does

- **Sign in with Plex** the TV way: a 4-letter code you enter at plex.tv/link.
- **Browse** your movie and TV libraries, and **play** (direct play for MP4/MOV, otherwise Plex remuxes to HLS).
- **Trivia overlay**: the current note appears top-right, away from dialogue subtitles. Swipe down during playback
  for the **Trivia** panel with the note's source, the exact quote and a QR code to open the link on your phone.
  The transport bar's trivia menu switches Off / Light / Medium / Heavy on the fly.
- Each title's page lists every note with its proof, and says where the notes came from and whether they were fitted
  to your file.

Where notes come from, in order:

1. **Your Factrack server**, if you set its address in Settings. It returns notes already fitted to the exact file
   (`GET /api/v1/plex/{ratingKey}/notes`).
2. **The community tracks** (`raw.githubusercontent.com/cmgfender/factrack/dist`), fitted on the Apple TV using the
   file's own text subtitles from Plex when it has some.
3. **A sample built into the app** (The Shawshank Redemption, `tt0111161`) so it can be tried before the community
   files are published.

There's also a **demo** (Settings, or the sign-in screen) that plays Apple's public test stream with demo notes, so the
overlay can be tried without a Plex server.

## Try it on your Mac in one command (no Xcode needed)

The player also runs as a Mac app, built with just Apple's Command Line Tools (`xcode-select --install`):

```bash
gh repo clone cmgfender/factrack-player && cd factrack-player
swift run FactrackMac
```

Sign in with the code at plex.tv/link, pick a movie, press Play: notes pop up top-right in the player window, and
clicking one shows its proof. "Play the demo" works without Plex. The trivia amount is in the toolbar; Factrack server
and community settings are under Factrack Player, Settings (⌘,).

## Try the Apple TV version on your Mac (needs Xcode)

You need Xcode 16 or newer and Homebrew.

```bash
gh repo clone cmgfender/factrack-player && cd factrack-player
scripts/run-on-mac.sh --demo   # the overlay on a test video, no Plex needed
scripts/run-on-mac.sh          # the real app: sign in with Plex, browse, play
```

It builds the app, opens the Apple TV simulator and launches it. In the simulator, the arrow keys move, Return
selects and Esc is the Menu button (or use Window, Show Apple TV Remote; swipe down there for the proof panel).

## Run it on your Apple TV

Run `scripts/run-on-mac.sh` once (it generates `App/FactrackPlayer.xcodeproj`), then `open App/FactrackPlayer.xcodeproj`.
In Xcode: select the FactrackPlayer target, Signing & Capabilities, pick your Team (a free Apple ID works). Pair your
Apple TV (Window, Devices and Simulators; on the Apple TV: Settings, Remotes and Devices, Remote App and Devices),
choose it as the run destination and press Run.

## Add Factrack to your own Swift player

```swift
// Package.swift
.package(url: "https://github.com/cmgfender/factrack-player", branch: "main")   // product "Factrack"
```

```swift
import Factrack

// 1. Get a track: one GET of a prebuilt file (or FactrackServer(base:).notes(plexRatingKey:) for a Plex item).
guard let track = try await FactrackClient().track(imdb: "tt0111161", level: .medium) else { return }

// 2. Optional: fit it to the copy you're playing, using its own dialogue subtitles.
let (fitted, stats) = Factrack.sync(track, cues: Factrack.parseSRT(dialogueSRT))

// 3. Show the right note at the right moment.
let watcher = FactrackPlaybackObserver(player: avPlayer, track: fitted) { note in
    myOverlay.show(note)   // nil when nothing is showing; note.sources has the proof
}
```

Also: `Factrack.compile(bundle, set:level:lang:)` to pick notes yourself from a `bundle.json`,
`Factrack.toSRT(track)` and `Factrack.toCombinedSRT(track, dialogue:)` to write subtitle files.

The library is a port of the reference Python library in the format repository and passes the same conformance
files (`Tests/FactrackTests/vectors`, refreshed with `scripts/update-vectors.sh`). Run `swift test` on a Mac.

## Project layout

| Path | What |
| --- | --- |
| `Sources/Factrack` | The Swift library (Foundation only) |
| `Sources/FactrackPlex` | A small Plex client and "find the trivia for this Plex item", shared by both apps |
| `Sources/FactrackMac` | The Mac app (`swift run FactrackMac`) |
| `Tests/FactrackTests` | Conformance tests against the shared vectors |
| `App/` | The tvOS app (`project.yml` is the XcodeGen spec) |
| `scripts/` | Simulator screenshots, vector refresh |

CI (GitHub Actions, macOS) runs the library tests, builds the app for the tvOS Simulator and takes screenshots.

## Known limits (it's a proof of concept)

- The Plex token is kept in UserDefaults, not the Keychain.
- No watch-progress reporting to Plex, no resume, no subtitle or audio track picker.
- Fitting on the Apple TV needs text (SRT) subtitles that Plex will hand out; image subtitles can't be read, and then
  notes play at the reference copy's times. A Factrack server fits them properly.
