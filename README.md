# Playlist Crate

Playlist Crate is a planned Mac app for turning a playlist track list into a DJ crate using audio files you have access to.

## First version

1. Import a Spotify account-data playlist export or a track-list CSV.
2. Choose a local music folder. Match tracks using file tags, and show which tracks are ready, need review, or have no file. Keep extended mixes, radio edits, and remixes distinct.
3. Select individual tracks or export all available tracks to a crate folder. Record successful copies and check that the files still exist before skipping them on later exports.
4. Reimport a playlist any time. Keep existing matches and show newly added tracks so you can refresh a crate without copying the same files again.

## Proposed setup

- SwiftUI for the Mac app and SQLite for saved playlists, file matches, and export history.
- Audio comes from folders you choose, including files you download directly from artists and labels. Missing tracks stay on a checklist until you add their files.
- Playlist imports, audio, and the app database stay on your Mac.
- Add live playlist-link refresh through Spotify's official API if the Personal tier fits. The Spotify app owner needs Premium. See [Spotify's access tiers](https://developer.spotify.com/personal/documentation/web-api/concepts/access-tiers).

The first DJ export format will depend on the software the crate is going into.
