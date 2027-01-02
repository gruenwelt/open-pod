# Open Pod karaoke

## On the phone

The song picker fills in as Open Pod confirms lyrics. Search prioritizes matches. A yellow clock indicates line timing or partial word timing. A green clock indicates word cues on every visible line. A star means that both word timing and the backing track are available. A green crossed-out microphone means a matching backing track and vocal file are available on the phone or in the linked folder. Tap **Timed lyrics** or **Backing track** above the songs to filter, or select both. The refresh button rechecks the server. Online, the picker reuses results for a day and rechecks missing lyrics after an hour. Offline, it shows downloaded songs with cached lyrics.

1. Choose **Karaoke** from the wheel, the library sidebar or Track tools. Try the virtual library for a short demonstration. When you select a song, regular playback pauses and your usual queue stays intact.
2. Select **Solo** or **Duet**. In Duet, mint is A and pink is B. When singer metadata is missing, lines alternate. Hold a line to assign it to A, B or both for this song. A countdown appears up to five seconds before the first timed line.
3. Tap a timed line to jump there. Text scrolls with the song when timestamps are available. Individual words light up only when there are word timings. Scroll plain lyrics yourself. Offline mode can reuse previously viewed karaoke lyrics while they remain cached.
4. Use **Settings → Karaoke → Lyric text size** to change the font size. During a song, open **Karaoke settings → Practice** to adjust speed or shift existing lyric timing. Positive timing values bring the lyrics forward. To rehearse, set the loop start, let at least a second play, then set the loop end. Clear the loop to continue.
5. Tap the microphone to see your level and pitch, then tap **Hear my voice** to sing through the speaker. Tap **Mute voice** to keep just the meter and scoring, or tap the mic again to stop capture. The app never saves or uploads your microphone audio. Backgrounding, interruptions, unplugging a route or leaving karaoke stops capture. Tap **×** during a song to stop playback and the mic and return to the Karaoke song list. Your queue, search, filters and Solo or Duet selection stay in place. Tap **×** on the list to leave Karaoke.
6. Use **+** to queue other tracks. At the end, the next starts automatically. The party queue and karaoke favorites are saved on this phone for the signed-in library.

### Song list actions

Tap the crossed-out microphone beside a song to confirm vocal removal without starting playback. A green microphone opens a prompt to play the existing backing track. Tap the clock to generate word timing for plain lyrics or redo existing timestamps. Use the **Karaoke ready** filter for songs with a star. These actions require your own library.

### Your songs and scores

Open the filter beside the history button to choose **Karaoke favorites**, **Recently sung**, **Karaoke ready** or **Party queue**. The song menu (…) lets you favorite a track for karaoke without changing your music favorites in Navidrome. The history button shows up to 500 performances on this phone. A completed song advances the party queue automatically. At the end you can sing again or choose another song.

For scored performances, pitch accuracy is the proportion of scored samples within 50 cents of the reference pitch, allowing octave changes. Best streak measures consecutive accurate 100 ms intervals. The overall score averages the available channel scores. Personal bests for shared and separate inputs are stored independently.

### Prepare one song or a playlist

Tap **… → Prepare for karaoke** beside a song or the checklist above the list for a playlist. Select a Navidrome playlist or use the party queue or filtered selection. The app lists missing steps before you start. Prepared songs are skipped. Keep the screen open and review drafts and proposed word timings when prompted. Cancel to stop the remaining work. You can reopen preparation to check what remains. A partial timing result may still need corrections.

### Edit lyrics and timing

Tap **… → Edit lyrics** to correct text. Start playback and tap **Tap to sync** as each line begins. Tap a line time to select that line and move the playback position. Save edits before selecting individual lines for a timing retry. The aligner uses the song as context and applies accepted changes only to matching selected lines. Changed lines lose outdated word highlights until you retime them. Under **…**, use **Undo last edit** for the previous saved copy, or **Restore from Navidrome** to fetch the current server version. Review and confirm the replacement. These actions change the karaoke copy and can sync to the chosen folder.

### On-device vocal removal

Open Pod checks the phone’s cache first, then your optional save folder. If there is no backing track, choose **Remove vocals** or **Play original**. The choice applies to the current song, including in the party queue. Choosing **Remove vocals** loads a saved copy or retrieves the recording from your server, then separates the audio locally and prepares a pitch guide. Keep the app open during preparation. Turn off **Ask to remove vocals** in **Settings → Karaoke** to play originals whenever no backing track exists. The virtual library continues to use its bundled tracks.

In **Karaoke settings → Practice**, **Original vocals** starts at 0%. Raise it to mix the recorded singer back in. **Voice volume** controls your microphone. If preparation fails, Open Pod can still play the original song. **Center reduction** can soften the singer in stereo recordings and can affect instruments too.

### AI models

Open **Settings → Karaoke → AI models** and download the models you need. The clock and microphone show missing models and a shortcut to these settings. Neither button starts a model download. Playing an existing backing track and following existing timestamps work without downloading a model.

- **Remove vocals** uses [UVR-MDX-Net Inst HQ 3](https://huggingface.co/gyoom/UVR-MDX-CoreML), about 33 MB. Older iPhones may take longer. The [license](OpenPod/MDX-LICENSE.txt) ships in the app.
- **English word timing** uses [wav2vec 2.0 Base 960h](https://huggingface.co/ssmall256/wav2vec2-base-960h-ctc-coreml), about 189 MB. It requires iOS 18 and existing English lyrics. The [license](OpenPod/Wav2Vec2-LICENSE.txt) ships in the app.

- **Generate lyrics** uses [Whisper Large v3 Turbo](https://huggingface.co/argmaxinc/whisperkit-coreml) in the compressed 626 MB format, about 630 MB including the tokenizer.
- **Multilingual word timing** uses [Qwen3 ForcedAligner 0.6B INT8](https://huggingface.co/aufklarer/Qwen3-ForcedAligner-0.6B-CoreML-INT8), about 1.08 GB. It places existing words against the vocal recording.

Whisper and Qwen require iOS 18 or later. Each is a separate optional download. Open Pod verifies each file before installation. It only loads the model after confirmation. Whisper can stay in memory during the session and is released on exit, backgrounding, memory pressure or before running separation or Qwen. Keep the app open while processing. If the phone gets too warm, wait for it to cool before retrying.

The phone downloads all four models from [Open Pod’s GitHub release](https://github.com/gruenwelt/open-pod/releases/tag/karaoke-models-v1.0). If GitHub is unavailable or the archive fails verification, the app tries the corresponding model on Hugging Face. It checks the ZIP and every model file against the expected size and SHA-256 digest. If both sources fail, retry later. The download respects offline mode and your Wi-Fi preference. Song audio, lyrics and Navidrome credentials stay out of these requests.

When you open **AI models** online, the app checks [open-pod.de](https://open-pod.de/karaoke-models.json) for compatible versions of all four models. Pull down to refresh. Tap **Update** to install an available version. The phone checks that the updated models can load and checks the vocal separation and wav2vec processors with test predictions before switching. If the update fails, the previous copy remains available. Each phone keeps its own models for offline use. The original download links and checksums ship with the app so you can still download the initial versions if the website is unavailable.

Open **Settings → Karaoke → Karaoke storage** to review model, audio and lyric storage. Delete local generated audio or corrections separately, or open **AI models** to remove a model. Deleting a correction also removes the local undo copy. Shared files remain in the selected folder and can be restored by syncing. Disconnect the folder first to keep its contents from returning.

### Preparing audio

On-device preparation supports songs up to ten minutes, with a second decoded sample limit for high-resolution files. Thermal pressure, limited storage or unsupported audio can prevent separation. The app keeps completed pairs in a purgeable cache per server account. Offline playback needs cached lyrics and both audio files. Keep originals on your server.

### Save folder and sync

Karaoke works on your phone with your existing Navidrome connection. Saving to Files is optional. In **Settings → Karaoke → Save folder & sync**, choose what to include, then tap **Choose save folder**. Pick one dedicated folder outside your music library. Choose **On My iPhone** to keep files on one device. For sharing, select the same writable iCloud Drive or network folder in Files on each phone and use the same Navidrome address and username.

Open Pod creates album folders inside the selected folder and a folder for each song inside its album. Short identifiers keep different recordings and albums with the same title separate. Tracks without an album use **Unknown Album**. Keep the generated names intact so Open Pod can find the files again.

- **Backing tracks & vocals** saves the two generated audio tracks and pitch guide together under **Audio**. This option starts on.
- **Lyrics & timestamps** saves available lyrics and timing for songs you open in Karaoke. This option starts off.
- **Timing adjustments** saves your timing correction for each song. This option starts off. The most recent adjustment wins.

New files are saved as you use Karaoke. Tap **Sync now** to include previously cached tracks and retry failed saves. Reopen or refresh the song list on another phone to discover files. Playing a shared track copies the audio to that phone’s cache. Your file provider handles transfers between devices. Anyone with access to the folder can read the saved files.

Disconnecting the folder leaves existing copies in place. You can still play cached songs when the folder is unavailable. These settings leave your Navidrome library unchanged.

### Live sound

Open **Karaoke settings → Sound** during a song. **Hear my voice** can also start the mic directly. Start at low volume and keep the speaker clear of your hands. **Voice volume** starts at 35%. **Music volume** changes the backing separately. **Reverb** starts off and blends in a small room effect. With the phone speaker and mic active, **Speaker boost** uses available headroom to compensate for quieter playback. Move it to zero to disable compensation. System volume stays under your control.

The app requests a 5 ms audio buffer. The displayed value is the actual buffer duration, which is only part of the total delay. Supported routes use echo cancellation. A peak limiter and a detector for sustained whistles reduce feedback risk. If the detector trips, the app mutes monitoring and reduces the voice setting. Lower the volume before re-enabling it. If you hear a whistle or excessive delay, mute your voice or try wired headphones. Switching the audio route may require turning the microphone back on.

### Scoring

Scoring requires the microphone and a prepared track with a usable pitch guide. One phone mic gives a shared score for the dominant pitch, even in Duet. For two scores, connect a USB audio interface or receiver that delivers two independent channels. Assign A to left and B to right on the receiver. Select **Duet**, turn on the mic, then enable **Two separate USB microphones** in settings. Check the two meters by singing individually. A receiver that mixes both singers into one channel cannot identify them separately.

The phone compares pitch with a single estimated vocal melody in 100 ms intervals. It accepts octave shifts and ignores gaps in the guide. Unpitched input during a scored interval counts as a miss. With separate inputs only the assigned channel is scored on a solo line. On shared lines both are compared to the same melody. Scores start after five valid reference intervals. Changing singers or split mode resets the score. Harmony, speaker bleed, mic latency and separation artifacts can affect the estimate. Use low speaker volume or wired headphones to reduce bleed.

### Generate lyrics on demand

In the Karaoke list, tap **Generate lyrics** beside **Solo** and **Duet**. With larger accessibility text, the button appears below the two modes. **Missing lyrics only** starts on. Turn it off to try a song that already has lyrics. Select a song up to ten minutes long and confirm the request. The app uses existing isolated vocals when available and asks before creating a new backing track and vocals. Choose **Automatic** or set **Song language** manually, for example German, Russian or Chinese.

Tap a time to listen, edit the draft and clear unwanted lines. Orange marks possible repetitions or long phrases. Singing can cause transcription errors even in unmarked lines. Saving replaces the karaoke copy and its timing only after confirmation. Turn on **Lyrics & timestamps** for the selected folder to sync saved drafts. Navidrome stays unchanged. Drafts have approximate line times. Tap the clock separately for word timing.

### On-device word timing

Choose a song up to ten minutes long with existing lyrics. Tap the clock. Open Pod checks for a matching backing track and isolated vocals on the phone and in the selected folder when audio sync is enabled. If found, it uses the vocals and leaves the backing track alone. Otherwise, the clock explains why isolated vocals are needed. Download the required models if prompted and confirm **Remove vocals and time lyrics**. Keep the app open during preparation. Cancelling before confirmation creates nothing.

**Automatic** selects wav2vec for detected English and Qwen3 otherwise. You can override this in **AI models** or on the confirmation screen. Qwen uses line times to work in short windows. When they are missing, Whisper first estimates line positions while keeping the original words. Unreliable matches can leave some lines without word highlighting. Check the preview before saving.

For English wav2vec, the phone first matches the supplied words to the isolated voice without using old timestamps. Overlapping voices, repeated passages or another version of a recording can make the full match unreliable. This feature requires existing lyrics.

If a complete match fails and the song has usable line times, Open Pod automatically tries **Partial word timing**. It checks groups of four lines against the same vocal analysis. It proposes changes only for lines with strong evidence in both passes and consistent word positions. Existing word starts can move by at most half a second. Uncertain lines keep their previous cues. If no line qualifies, the app leaves the timings alone.

The preview shows the number of proposed and unchanged lines. Use the arrows to visit each proposed line, tap the time to return to its start, and use **Preview vocals** to listen. The slider lets you check the rest of the song. Choose **Use these timings** to accept the entire proposal or **Cancel** to keep your current timings. You can reuse the backing track either way.

Accepted results take priority over Navidrome timestamps in Karaoke and start without the previous manual timing shift. You can adjust the shift again during playback. To share the result, turn on **Settings → Karaoke → Save folder & sync → Lyrics & timestamps** and select the same folder and server account on both phones. New approvals write **Lyrics.json** automatically. Tap **Sync now** for older corrections or after a folder becomes accessible again. Refresh Karaoke on the receiving phone and open the song. The newest accepted timing wins. No server files are edited.

### Navidrome word timing

Open **Settings → Karaoke → nd-lyrics** to read the server plugin’s setup instructions. Select **Best sync level** in the plugin to prefer word timing. The link opens documentation and leaves the server configuration unchanged.

Open Pod requests enhanced lyrics from Navidrome. A compatible source can provide word cues in TTML or enhanced LRC. Check which song details the providers receive before enabling them. Navidrome may select local text ahead of plugins. Test with one song and check the lyric source order before changing server-wide preferences.

Always match the exact recording. A live performance, studio version and duet can have different timing even if they have the same number of lines. The manual timing control shifts existing timestamps by up to five seconds per song.
