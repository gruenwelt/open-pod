# Open Pod karaoke

## On the phone

The song picker fills in as Open Pod confirms lyrics. Search prioritizes matches. A green clock means line or word timing is available. A green crossed-out microphone means a matching backing track and vocal file are available on the phone or in the linked folder. Tap **Timed lyrics** or **Backing track** above the songs to filter, or select both. The refresh button rechecks the server. Online, the picker reuses results for a day and rechecks missing lyrics after an hour. Offline, it shows downloaded songs with cached lyrics.

1. Choose **Karaoke** from the wheel, the library sidebar or Track tools. Try the virtual library for a short demonstration. When you select a song, regular playback pauses and your usual queue stays intact.
2. Select **Solo** or **Duet**. In Duet, mint is A and pink is B. When singer metadata is missing, lines alternate. Hold a line to assign it to A, B or both for this song. A countdown appears up to five seconds before the first timed line.
3. Tap a timed line to jump there. Text scrolls with the song when Navidrome supplies timestamps. Individual words light up only when there are word timings. Scroll plain lyrics yourself. Offline mode can reuse previously viewed karaoke lyrics while they remain cached.
4. Open **Karaoke settings** to adjust speed, text size or lyric timing. Positive timing values bring the lyrics forward. To rehearse, set the loop start, let at least a second play, then set the loop end. Clear the loop to continue.
5. Tap the microphone to see your level and pitch, then tap **Hear my voice** to sing through the speaker. Tap **Mute voice** to keep just the meter and scoring, or tap the mic again to stop capture. The app never saves or uploads your microphone audio. Backgrounding, interruptions, unplugging a route or leaving karaoke stops capture. Use the **×** to exit.
6. Use **+** to queue other tracks. At the end, the next starts automatically. The party queue lasts until you exit.

### On-device vocal removal

Open Pod tries your optional linked folder first, then the on-device cache. If there is no backing track, choose **Remove vocals** or **Play original**. The choice applies to the current song, including in the party queue. Choosing **Remove vocals** loads a saved copy or retrieves the recording from your server, then separates the audio locally and prepares a pitch guide. Keep the app open during preparation. Turn off **Ask to remove vocals** in Karaoke settings to play originals whenever no backing track exists. The virtual library continues to use its bundled tracks.

In **Karaoke settings → Practice**, **Original vocals** starts at 0%. Raise it to mix the recorded singer back in. **Voice volume** controls your microphone. If preparation fails, Open Pod can still play the original song. **Center reduction** can soften the singer in stereo recordings and can affect instruments too.

The first use needs the [MDX-Net Inst HQ 3 model](https://huggingface.co/gyoom/UVR-MDX-CoreML). If the model is missing, Open Pod downloads about 32 MB from Hugging Face and checks the package against pinned hashes. Only model files are requested from that host. Audio stays between your server and device. The Wi-Fi download preference applies to the model and song. The [model license](../OpenPod/MDX-LICENSE.txt) ships in the app.

On-device preparation supports songs up to ten minutes, with a second decoded sample limit for high-resolution files. Thermal pressure, limited storage or unsupported audio can prevent separation. The app keeps completed pairs in a purgeable cache per server account. Offline playback needs cached lyrics and both audio files. Keep originals on your server. A linked folder is still useful for long songs or difficult live recordings.

### Live sound

Open **Karaoke settings → Sound** during a song. **Hear my voice** can also start the mic directly. Start at low volume and keep the speaker clear of your hands. **Voice volume** starts at 35%. **Music volume** changes the backing separately. **Reverb** starts off and blends in a small room effect. With the phone speaker and mic active, **Speaker boost** uses available headroom to compensate for quieter playback. Move it to zero to disable compensation. System volume stays under your control.

The app requests a 5 ms audio buffer. The displayed value is the actual buffer duration, which is only part of the total delay. Supported routes use echo cancellation. A peak limiter and a detector for sustained whistles reduce feedback risk. If the detector trips, the app mutes monitoring and reduces the voice setting. Lower the volume before re-enabling it. If you hear a whistle or excessive delay, mute your voice or try wired headphones. Switching the audio route may require turning the microphone back on.

### Scoring

Scoring requires the microphone and a prepared track with a usable pitch guide. One phone mic gives a shared score for the dominant pitch, even in Duet. For two scores, connect a USB audio interface or receiver that delivers two independent channels. Assign A to left and B to right on the receiver. Select **Duet**, turn on the mic, then enable **Two separate USB microphones** in settings. Check the two meters by singing individually. A receiver that mixes both singers into one channel cannot identify them separately.

The phone compares pitch with a single estimated vocal melody in 100 ms intervals. It accepts octave shifts and ignores gaps in the guide. Unpitched input during a scored interval counts as a miss. With separate inputs only the assigned channel is scored on a solo line. On shared lines both are compared to the same melody. Scores start after five valid reference intervals. Changing singers or split mode resets the score. Harmony, speaker bleed, mic latency and separation artifacts can affect the estimate. Use low speaker volume or wired headphones to reduce bleed.

### Word timing

Open **Settings → Karaoke → nd-lyrics** or the same link under **Karaoke settings** to read the server plugin’s setup instructions. Select **Best sync level** in the plugin to prefer word timing. The link opens documentation and leaves the server configuration unchanged.

Open Pod requests enhanced lyrics from Navidrome. A compatible source can provide word cues in TTML or enhanced LRC. Check which song details the providers receive before enabling them. Navidrome may select local text ahead of plugins. Test with one song and check the lyric source order before changing server-wide preferences.

Always match the exact recording. A live performance, studio version and duet can have different timing even if they have the same number of lines. Prepared audio and pitch guides do not generate lyric timing.

## Optional local preparation

This works with stock Navidrome. Keep your existing lyrics provider. No Navidrome plugin, server credentials, database access or new network endpoint is needed. The companion reads audio files you provide and writes to a separate folder. Only process music you are authorized to use. Keep the output private and outside all indexed music folders.

On a Mac with Python 3.12 and FFmpeg (including ffprobe), run these commands from the repository root. The first preparation downloads the Demucs htdemucs model. Inference runs locally on the CPU by default. On a Mac with a supported Apple GPU, add `--device mps` to use Metal acceleration. Changing devices reuses previously prepared tracks. If the GPU is unavailable or runs out of memory, use `--device cpu`. Allow space for two AAC files per song and temporary working files. Long files require more memory.

```sh
python3.12 -m venv .venv-karaoke
source .venv-karaoke/bin/activate
python -m pip install -r Companion/requirements.txt
python -m unittest discover -s Companion
python Companion/prepare.py OpenPod/Tour.bundle /tmp/open-pod-demo --limit 1
```

The example prepares the first bundled demo track. Copy that output folder to a private location accessible in Files on the iPhone. Choose **Karaoke settings → Choose prepared folder** and open **Golden Hour** in the virtual library to test the mix. The demo uses practice text over instrumentals, so there may be no pitch score. To run the optional iOS integration test, copy that same folder into the test app’s Documents directory as **CompanionFixture**.

To check a whole sample in the simulator, copy the output to **Documents/PreparedLibraryFixture** in the test app. Include a local **tracks.json** array of unique Navidrome song records with id, title, size in bytes, duration in seconds and path. Run `testKaraokePreparedLibrary` to verify matching and both audio tracks for each record. Keep the fixture private and outside the repository.

For your own library, replace both paths below. The source can be a read-only mount of your server’s music directory. Pick a separate output per library. Start with one track, verify it in the app, then run the watch command.

```sh
python Companion/prepare.py "/Volumes/Music" "/Volumes/Karaoke" --limit 1
python Companion/prepare.py "/Volumes/Music" "/Volumes/Karaoke" --watch 900
```

Keep the process running on a machine that can see the music files, or schedule the command without `--watch` for repeated single passes. A watch pass checks again 900 seconds after the last pass finishes. New or changed files are processed, while completed files with unchanged relative path, byte count, modification time and recipe version are skipped. Move finished downloads into the source folder atomically where possible. Failed tracks are retried on later passes. Source files are never changed. Old versions of output files are retained. Run only one writer per output folder.

Make the output folder available in Files, for example via a private file share. Select it in karaoke settings while connected to the matching Navidrome account. Keep it accessible when starting a song. The phone copies the two audio files into its purgeable cache before playback. **Disconnect folder** forgets the folder permission. It does not erase the output or clear existing cache files.

The app looks up the relative file path first. When Navidrome supplies a virtual path, it uses the completed scan’s catalog of unique title and file size pairs, then checks the duration within two seconds. Unmatched and ambiguous entries fall back to regular playback. If a prepared track fails to play, **Retry** uses the original. The companion creates no lyrics, word timestamps or separate harmony guides.
