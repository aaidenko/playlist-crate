# Playlist Crate

A Mac app that matches Spotify playlists against your own audio files and exports Rekordbox crates. Refresh a playlist as it grows and reuse copies already in your export folder.

## Start

Requires macOS 14 or newer. For a source build, use Xcode 15.3 or later with the command-line tools configured.

```sh
./scripts/build-app.sh
open "dist/Playlist Crate.app"
```

1. **Import a playlist.** Paste a Spotify playlist link after connecting Spotify, or import a CSV or a Playlist JSON file from your Spotify account-data export. A CSV needs `Title` and `Artist` headers. Optional columns include `Duration MS`, `Duration Seconds`, `Spotify URI`, and `ISRC`. Reimport the same CSV path to refresh its playlist.
2. **Watch your folders.** Click **Watch Downloads** and confirm the folder. Add any existing music folders in Settings. Playlist Crate scans them while the app is open and checks for arrivals when it starts again. The app uses title, artist, and duration when available. Open a track to review uncertain mixes or choose a file manually.
3. **Export to Rekordbox.** Choose **Export All Available** or select track checkboxes and choose **Export Selected Tracks**. Choose a crate folder the first time. In Rekordbox, use **File → Import → Import Playlist** to open the resulting M3U8. [Rekordbox manual](https://cdn.rekordbox.com/files/20261125175011/rekordbox7.3.0_manual_EN.pdf#page=40)
4. **Refresh when the playlist changes.** Click **Refresh** for a linked Spotify playlist or reimport the playlist file. The full export replaces its M3U8 in playlist order. The selection export writes a separate M3U8. Both reuse identical audio already in the export folder, even across playlists. Exported audio stays usable after its original is cleared from Downloads.

M3U8 entries point to the copied files inside the crate folder. Keep that folder in place for Rekordbox to find the files. After an update, import the refreshed M3U8 into Rekordbox again.

## Spotify links

Create a Personal Web API app in the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard). Add this redirect URI to the dashboard exactly as shown.

```text
http://127.0.0.1:48731/callback
```

Open **Settings → Spotify**, enter the Client ID, and click **Connect Spotify**. The sign-in happens in your browser. Spotify requires Premium for the app owner, and access depends on the playlist and your account. [Spotify Personal access](https://developer.spotify.com/personal/documentation/web-api/concepts/access-tiers)

## YouTube reference links

Each missing track has a YouTube search link. To see candidate video links inside the app, enable YouTube Data API v3 in a Google Cloud project, restrict an API key to that API, and save the key in **Settings → YouTube reference links**. Then look up a single track or use **Find YouTube Links** for the playlist's missing tracks. Check the artist/channel and mix before relying on a match. [YouTube Data API setup](https://developers.google.com/youtube/data/guides/implementation/search)

Audio enters Playlist Crate through local files you choose. The Spotify connection reads playlist metadata, and YouTube results open as reference links.

## Local data and tests

Playlists, file matches, and export paths persist in `~/Library/Application Support/Playlist Crate/library.sqlite`. Spotify refresh tokens and optional YouTube API keys are stored in macOS Keychain. Exports contain copies of the audio files you select.

Run the automated tests with `swift test`. They cover playlist import and refresh, Spotify pagination with simulated responses, mix ambiguity, folder rescans, persistence across restarts, and repeat exports.
