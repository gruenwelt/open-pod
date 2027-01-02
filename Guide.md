# Open Pod feature guide

On a regular iPhone, use the click wheel in portrait and rotate to landscape for the library. In landscape, drag the scrubber beside the song title to seek. Adjust volume with the phone buttons or turn the wheel on Now playing in portrait. Tap **Artist** or **Album** above the song list to filter it. Choose **All** to clear that filter. Touch and hold a name in the list for playlist and download options.

On iPhone Duo, the wheel stays on the cover in either orientation. Unfold to see the library. Open **Settings** from the wheel menu or tap the gear in the library.

On first launch, watch the click wheel move through the sample library, select a song and adjust volume. The tour keeps the Arcade skin and red wheel on both devices. Tap **Skip** at any time or **Done** at the end. Replay it in Settings → Support → Show demo.

Choose **Virtual demo server**, **Connect your own server** or **No thanks** after the offline tour. The demo plays three bundled songs and a simulated station without a network connection. In the demo or after disconnecting, choose **Settings → Connect your own server**. If already connected, choose **Settings → Server & library → Connect your own server** to enter your own server address, username and password. Your saved login takes priority on future launches. **Disconnect** leaves the player signed out.

Under **Settings → Library & gestures → Now playing**, enable the visualizer separately for radio or songs. By default radio shows a note and songs display their cover when available. Turn on **Lyrics on front screen** here or in **Track tools** for the current song. When lyrics are available, they replace the artwork or visualizer, header, stars and artist/album line. Tap **×** beside the song title to turn lyrics off for this and following songs. Your other display settings are preserved. Bars use measured levels where available and a repeating pattern otherwise. Reduce Motion stops the animation.

On CarPlay, Home shows recent music and radio. Use Library for your collection, favorites and downloads. Select Radio for stations. Available controls vary with the car and iOS. Use Settings → Siri & Shortcuts for voice commands and Settings → Widgets for Home Screen controls.

Under **Settings → Theme → Appearance**, choose System (the default), Light or Dark. **Settings → About → Rate Open Pod** opens the review page on App Store installations. Version, privacy and license details are at the bottom of Settings.

## Play and discover

The inside view defaults to Contemporary. Choose Classic, Classic Reimagined or Contemporary under **Settings → Library layout**. Opening Favorite songs, Recently added or Recently played from Home selects Library in the top bar. In Contemporary, tap a Home song to play it and open its album. Switch between lists and artwork in Library views. Use the download button beside a song or use **Settings → Downloads → Download latest 24 songs**. The app uses the 24 most recently added dated songs, skips saved and queued tracks, and shows the remaining count and size before downloading.

Group your stations by country or show them together. Turn on Radio Browser to search the public directory, listen before importing and add stations to your own server. Searches send your query, filters and any coordinates you enter to Radio Browser. The app does not request your device location.

Tap the playing song title or long-press a song on the front screen (or long-press the center wheel button on a song or while it plays), or long-press a song inside. Each action opens **Track tools**. Tap a rating from one to five stars. Tap the same rating to clear it. Hearts still control favorites.

Choose **Lyrics**, then **Show lyrics**. Timed lines follow playback and tapping a timed line seeks within the current song. Untimed text is static. Artist details, artwork, related songs, and similar artists depend on server metadata and plugins. Opening artist details can request the supplied HTTPS artwork URL. Tap a similar artist to search your library.

**Radio** and **Settings → Sync & playlists** group stations by two-letter country prefixes. For example, GB_Example Radio [News, Talk] appears under United Kingdom as Example Radio with separate News and Talk tags. Stations without a country prefix stay on the main list. Use HTTPS for internet streams. Unencrypted local streams may work on trusted networks. iOS can block insecure streams or redirects. Radio is excluded from track history and ratings. Stations that send ICY metadata show the current song or program on the front screen, inside the radio list, and on the lock screen. Long-press a station on the front screen or tap its heart inside to mark it as a favorite; all saved stations appear in **Radio → Favorites** above the country list. Favorites are saved separately for each server account. Tap the heart on the radio now-playing screen to toggle the current station.

Long-press the wheel **Previous** or **Next** buttons (or the inside round buttons) to seek backward or forward through the current track.

## Playback and sync

- **Wi-Fi** defaults to 320 kbps MP3 and **Cellular / other** to 160 kbps MP3. Choose Original for untranscoded audio. Lossless playback needs a lossless source and a supported codec. Compatible tracks can stream directly. For a converted stream, Open Pod buffers the complete track in a temporary file before playback so the player can seek reliably. This can delay the start of longer tracks.
- **ReplayGain** uses track gain when available and limits the player volume to its maximum. It cannot boost beyond that limit.
- **Preload next song** queues the next file in advance for gapless playback. Network delays, codecs, repeat boundaries and encoder padding can still produce gaps.
- **Repeat** lets you repeat a single song or the whole queue. With repeat off, playback stops at the end of the last song. The sleep timer pauses playback after the chosen interval.
- **Sync play history** is off by default. When enabled it submits a play at half the song or four minutes, whichever is earlier. Offline submissions are not retried. The most recent local track and approximate position can be resumed from Settings after relaunch.
- **Save queue to Navidrome** asks before replacing the server queue. On a second device, select **Resume saved queue** to start at the stored position. Sync is manual. Duplicate copies of a song can resume at the first matching ID.
- **Bookmark current position** saves a position to Navidrome. Load bookmarks, tap a title to resume, or swipe to delete.

## Offline use

Long-press a song inside or use Track tools to download the original file. Long-press an album or artist on the front screen and choose **Download locally**, or long-press an album or artist name in the inside browser and choose **Download album locally** / **Download artist locally**, to download all of its songs. The same long-press menus can add every song from an album or artist to an existing playlist or create a new playlist for them. Downloads require Wi-Fi by default. Open **Browse → Downloads** or the inside **Downloads** source to play. Swipe a download in Settings to remove it. Downloads are account-specific, persist across sign-out, and are separate from the temporary cache. Delete unwanted files before disconnecting. Original files need a device-compatible format.

Optional caching requests a 320 kbps MP3 copy on Wi-Fi once a streamed track reaches the play threshold. This adds network traffic. Cached copies can be evicted. Original quality bypasses the MP3 cache. Clear the cache in Settings without removing downloads.

## Library and appearance

Use the server section to select a library for supported browsing requests. Playlists and queues are account-wide. Automatic refresh applies while the inside Navidrome source is open. Pick a default table sort, cover size, LCD color, wheel sensitivity and haptic intensity. Enable Vibration under iPhone Settings → Accessibility → Touch.

Use **+** beside Playlists to create one and long-press a song, album or artist to add them. An empty playlist shows a hint to browse a track, album or artist and add it. In **Settings → Sync & playlists → Manage playlists**, open a list to rename, reorder, remove entries or delete it. Save changes explicitly. Editing requires server permission. Test edits on a disposable playlist before editing a shared list.

## Customize the cover

Open Settings and select Skins in the Theme section. The preview changes as you choose a wheel color and a pattern, flat color or glow. The first swatches restore the original wheel or body independently. Reset appearance restores both. Your selections stay on the device and automatically soften in dark mode. The unfolded library keeps its own layout.

### Save a radio song

While a station plays, hold the wheel center in Now Playing or tap the identification button in landscape Radio. Save the broadcast title directly or choose Verify with Shazam. When there is no title, recognition starts automatically. Open Pod creates a signature from a short audio sample in memory, using the active station’s metadata stream if the player cannot supply audio, and sends the signature to Shazam. It does not record your microphone. Streams without accessible audio buffers may only support broadcast titles.

Open Radio → Saved Songs to find a track, search the connected library or swipe to delete. To merge favorites and saved songs, enable Settings → Radio sync on both devices using the same iCloud account, server address and Navidrome username. Sync is optional and may take time.

## Wheel and playback shortcuts

Turn the wheel to move one row at a time. In Now Playing the wheel adjusts volume.

In Settings → Siri & Shortcuts, choose what plays for music, radio and favorites. Try “Play radio in Open Pod” for your chosen station, or “Resume playback in Open Pod” for the current player or last saved playback. “Play a station in Open Pod” and “Play a song in Open Pod” prompt for a name. You can also say “Play song Skyfall in Open Pod” when the track is in your library. Radio → Last played shows up to 12 recent stations on this device for the current account. Say “Play my last radio station in Open Pod” to return to the last one.

To choose your own phrase, open Shortcuts, tap +, search for Open Pod, choose Play radio station and enter a station name. Name the shortcut “Morning radio” and say “Siri, Morning radio.” Choose Play a song and select a title for a music shortcut.

## Offline and library settings

**Keep offline** saves a copy at its cached quality, even without a connection. In **Settings → Downloads**, **Downloaded** includes originals and kept copies. **Cached** lists temporary songs. Turning on **Offline mode** stops playback and cancels pending downloads. Switch it off in Downloads to return to the regular menu. Export offline audio to Files before deleting Open Pod. Gapless playback prepares the next track in the player. Save ahead and Save behind control how many tracks are stored on Wi-Fi.

Add profile saves the current settings under a custom name. Station artwork selected in the editor is local to this device and account. Shared links lists existing Navidrome listening links and lets you revoke them.
## Karaoke

Open **Settings → Karaoke** for optional AI downloads, storage and folder sync. In Karaoke, use the song menu to prepare a track, edit its lyrics or add it to your karaoke favorites. See the [karaoke guide](Karaoke.md) for word timing, playback, scoring and playlists.
