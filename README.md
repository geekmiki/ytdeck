# YTDeck

A native macOS front end for yt-dlp. Imports your subscriptions (FreeTube, YouTube Takeout, NewPipe, Piped, Invidious, LibreTube, OPML or a list of links),
shows the latest uploads in a grid, and plays them in mpv with a near-instant start.

## Requirements
- macOS 14+, Xcode Command Line Tools (full Xcode not needed)
- `brew install yt-dlp mpv deno` (deno lets yt-dlp solve YouTube's JS challenges)

## Build and run
```
scripts/build-app.sh --open      # builds build/YTDeck.app and launches it
scripts/package.sh               # also makes build/YTDeck-<version>.dmg (drag to Applications)
scripts/package.sh --install     # and installs /Applications/YTDeck.app, then launches it
build/YTDeck.app/Contents/MacOS/YTDeck --selftest   # headless pipeline check with timings
```

## Importing subscriptions
The toolbar's Import menu replaces your subscriptions with a file, adds a file to them, or adds channels you paste. The format is detected from the content:

| Source | File |
|---|---|
| FreeTube | `profiles.db` (read directly from FreeTube's folder) or an exported `.db`/`.json`; profiles become groups |
| YouTube / Google Takeout | `subscriptions.csv` (header in any language) or the older `subscriptions.json` |
| NewPipe, Piped | JSON export |
| Invidious | JSON export (`"subscriptions": ["UC…"]`) or OPML |
| LibreTube | JSON backup; channel groups are kept |
| OPML | RSS readers, YouTube's old export; folders become groups |
| A list | one channel per line: link, `UC…` id or `@handle`; `# Name` starts a group |

Anything else is scanned for channel ids. `@handles` and `/c/` or `/user/` links are resolved to channel ids through YouTube, and channels without a name get it from their RSS feed. `YTDeck --import <file>` shows what a file would import without changing anything.

## Exporting subscriptions
The same toolbar menu, and File › Export Subscriptions, save your subscriptions as:
- **FreeTube** (`.db`): one profile per group plus "All Channels", so groups come back when you import the file in FreeTube or YTDeck;
- **NewPipe** (`.json`), also read by Piped, LibreTube, Invidious and FreeTube;
- **YouTube Takeout** (`subscriptions.csv`);
- **OPML**, for RSS readers, with one folder per group.

`YTDeck --export freeTube|newPipe|takeoutCSV|opml <subscriptions-file> <output>` converts a file from the command line.

## How the fast start works
1. The feed comes from each channel's RSS feed (all channels in well under a second);
   yt-dlp then fills in durations and view counts in the background.
2. When the pointer rests on a tile for 200 ms, yt-dlp resolves the direct stream URLs and caches them.
   YouTube refuses some fresh URLs (HTTP 403) for about 5 s; the app waits until the time yt-dlp reports,
   and falls back to the page URL if mpv still can't open them. `YTDeck --playtest <id>` checks this headlessly.
3. One mpv process idles in the background; a click sends the URLs over its IPC socket.
Measured: about 0.6 s from click to playback with a prefetched video, versus about 5 s for `mpv <youtube-url>`.

## Recommendations
Built from your 30 most recent watched videos (YTDeck's history plus FreeTube's, if present).
For each one the app fetches YouTube's "up next" list, then ranks candidates by how often and how high
they appear, how well their titles match your history's keywords, and which channels you watch.
Repeated channels and topics are penalised for variety. `YTDeck --recs` prints the ranking headlessly.

## Search and channel pages
Type in the toolbar field to filter what's on screen; press Return to search YouTube (results page as you scroll).
Filters above the results work like YouTube's: upload date, type (videos, channels, movies), duration, features (live, 4K, HD, HDR, subtitles, …) and sort. They are sent to YouTube and re-checked locally, because signed-out YouTube pads results with videos that don't match. `YTDeck --filters <query>` tests them.
Click a channel in the sidebar, or any channel name on a tile, to open its page (Videos, Shorts, Live).
Playlists show up in search results (or alone with Type: Playlists). A playlist page lists its videos; Play All starts the first at once and queues the rest in mpv (later pages are appended as they load), Shuffle loads the whole playlist first. `YTDeck --playlists <query>` tests them.
Both use YouTube's web client API (`InnerTube.swift`). Headless checks: `YTDeck --search <query>`, `YTDeck --channel <UC id>`.

## SponsorBlock
Sponsors and other community-marked segments are skipped in mpv by `Resources/sponsorblock.lua`, which the app loads into mpv and feeds per video (id, a 4-character hash prefix for the API, the chosen categories). Settings → SponsorBlock sets an action per category: skip, ask (Enter skips), or leave. In the player, b jumps back to the last skipped segment. Segments also show up as chapters. `YTDeck --sponsorblock <id>` prints what the script receives.

## Mini player
mpv can't use macOS's own picture-in-picture, so `Resources/miniplayer.lua` turns its window into a small borderless one that floats on top in a screen corner, on every desktop. Toggle with M in the player or ⇧⌘M in YTDeck; Settings → Playback sets the corner, the size and whether videos open in it. On macOS an open mpv window only moves when `force-window-position` is set, and it has to be resized before it is moved.

## Installing on another Mac
The app is signed ad hoc, not with a Developer ID, so on a Mac that didn't build it Gatekeeper blocks the first launch. Right-click YTDeck in Applications and choose Open (or allow it in System Settings → Privacy & Security). It still needs yt-dlp and mpv from Homebrew.

## Icon
`swift scripts/make-icon.swift` redraws `Resources/AppIcon.icns` with Core Graphics.

## Notes
- `@State` is a macro whose plugin ships only with full Xcode, so views use `@ViewState` (an alias of the wrapper).
- Data lives in `~/Library/Application Support/YTDeck/` (library.json, history.json).

## License
MIT, see [LICENSE](LICENSE). YTDeck is not affiliated with YouTube or Google.
