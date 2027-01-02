# Open Pod

A SwiftUI player for Navidrome on iPhone. Use the click wheel in portrait, then turn the phone sideways to browse the library. On iPhone Duo, use the wheel on the cover and unfold to browse artists, albums and songs side by side. The two screens share a queue, volume, favorites and Track tools.

[Website and demo](https://open-pod.de/#demo) · [Guide](Guide.md) · [Privacy](https://open-pod.de/privacy.html) · [Support](https://open-pod.de/support.html)

On CarPlay, open Home for recent songs and stations, Library for downloads and playlists, or Radio to tune in. Use Siri to play favorites. Choose Classic, Classic Reimagined or Contemporary. Browse cover art or use the sortable table. Hold the center button during live radio to save a broadcast title or identify a song with Shazam. Open Pod is free of ads.

## Karaoke preview

Choose **Karaoke** on the wheel or in the library sidebar. For a specific song, use **Track tools → Karaoke**. Select **Solo** or **Duet**. Tap a title to sing now, or use **+** to add it to a separate party queue. The virtual library has timed practice words.

Karaoke works with the existing Navidrome library. When no backing track is ready, choose **Remove vocals** or **Play original**. If you choose removal, Open Pod separates vocals on the phone, caches the result and prepares a pitch guide for scoring. Raise **Original vocals** in karaoke settings to hear the singer. Tap a song’s crossed-out microphone to prepare a backing track or tap its clock to generate or redo word timing for existing English lyrics on iOS 18 or later. Preview the result before saving. Download or update optional models in **Settings → Karaoke → AI models**. [Karaoke AI Models v1.0](https://github.com/gruenwelt/open-pod/releases/tag/karaoke-models-v1.0) includes the ZIPs, notices and checksums. The clock reuses existing isolated vocals or asks before creating the backing track and timing the lyrics together. See the [setup guide](Karaoke.md) for offline use and saving to Files. Choose one folder under **Settings → Karaoke → Save folder & sync**. Open Pod creates the album and song folders automatically. Tap the mic and choose **Hear my voice** for live monitoring. Karaoke settings has separate voice, music, reverb and speaker boost controls. Open Pod processes microphone audio locally without saving it.

## Privacy

The tour, virtual demo library and sample radio run offline. Open Pod has no advertising, analytics or developer telemetry. Saved credentials use Keychain. Your server and any stations you play handle their own requests. Radio Browser receives search filters when enabled. Shazam receives an audio signature for recognition. Optional iCloud sync uses your Apple account. The AI models settings check open-pod.de for updates. Model downloads use GitHub and may fall back to Hugging Face. These requests contain no audio, lyrics or Navidrome credentials. See the [privacy policy](https://open-pod.de/privacy.html).

## Build

Open `OpenPod.xcodeproj` in Xcode and run the OpenPod scheme on an iPhone simulator. The project targets iOS 17 and later and uses Apple frameworks without package dependencies. For a device build, select your signing team. CarPlay Audio needs an approved identifier. Set POD_CARPLAY to NO to build a fork without the entitlement. Use your own registered bundle identifier for a fork.

## Listen

The first launch offers a guided offline click wheel demo. Tap Skip or Done to finish or replay it from Settings → Support → Show demo. The preview does not use your personal library or credentials.

Choose **Virtual demo server**, **Connect your own server** or **No thanks**. The virtual library includes three original songs. **Radio → Open Pod Radio** plays the same recordings as a sample station. Demo edits last for the current session.

Choose **Settings → Connect your own server** in the demo or after disconnecting. When connected, use **Settings → Server & library → Connect your own server** to connect to Navidrome with your server URL, username and password. Include any base path in the URL. Use HTTPS with a trusted certificate. Plain HTTP is supported for private IPv4 addresses and local hosts on trusted networks. Use HTTPS for internet radio. Plain HTTP is unencrypted and can be blocked by iOS. Keep authentication tokens and signed URLs out of shared logs.

Turn the wheel to scroll. Press the center to select or MENU to go back. On Now playing the wheel adjusts playback volume. Hold a song on either screen for Track tools. Browse → Downloads shows local copies. Settings → Disconnect removes your saved login.

The app follows the system appearance and language by default. It includes Arabic, Danish, Dutch, English, French, German, Indonesian, Italian, Japanese, Korean, Malay, Norwegian Bokmål, Brazilian Portuguese, Russian, Simplified Chinese, Spanish, Swedish, Ukrainian and Vietnamese.

## License

[MIT](LICENSE) · © 2026 Open Pod contributors
