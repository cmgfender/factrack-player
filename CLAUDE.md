# Working on Factrack Player (factrack-player)

The open-source Factrack library for Swift (`Sources/Factrack`), the Plex/Jellyfin/Emby clients
(`Sources/FactrackPlex`), the media layer, and a barebones Apple TV player that shows them off.

## Who uses this

- The private Factrack apps (cmgfender/factrack-tv) pin this repo by **exact revision** in their
  `App/project.yml`. A fix here reaches them only when that pin moves: after a merge to `main`, bump the
  pin there to the new `main` commit.
- Public API changes (anything `public` in `Sources/Factrack` or `Sources/FactrackPlex`) can break
  factrack-tv: build it against your branch first with `FACTRACK_PLAYER_PATH=../factrack-player`.

## Tests

- `swift test` runs the library tests, including the conformance vectors in
  `Tests/FactrackTests/vectors/` shared with the Factrack format repo (`scripts/update-vectors.sh` pulls them).
  Don't edit a vector by hand to make a test pass.
- CI (`.github/workflows/ci.yml`) runs `swift test`, builds the Mac tools and the tvOS app, and takes
  simulator screenshots on every push.
- `scripts/run-on-mac.sh --demo` runs the player with the bundled demo clip and no server.
