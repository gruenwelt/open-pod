# Release checks

- Build the OpenPod scheme with the iOS 17 deployment target. Run the checks in Tests on a clean simulator.
- Check the offline guide, active playback while rotating and folding, search, VoiceOver, dark mode and right-to-left layouts.
- Confirm offline demo playback, Open Pod Radio metadata, local-only demo edits and personal server sign-in.
- Verify sign-in, library navigation and radio metadata using an authorized private Navidrome account. Keep private fixtures outside the repository.
- Check interrupted and background playback on a physical iPhone, including cellular and Wi-Fi.
- Verify the signed archive, device compatibility, screenshot sizes, contact details, privacy disclosures, rights and availability in App Store Connect before submitting.

## Karaoke preview

- Keep the preview bundle and widget separate from the stable installation. Verify the app and widget versions, signed entitlements, bundled notices and privacy declarations. Check for test fixtures and credentials before distribution.
- Compare the live model catalog with the four bundled entries. Check the version, size and digest of each asset. Exercise cancellation, retry, deletion and unavailable models.
- Check the song picker, filters, karaoke favorites, party queue, preparation, lyric drafts, partial timing, review, undo, practice controls and return to the list. Review the history with both completed and abandoned songs.
- Check a known recording and matching reference text for each supported timing language. Record missing coverage separately. Run `python3 Tests/check_karaoke_strings.py` to catch missing labels and format mismatches. Have native speakers review translated controls.
- Choose the same writable iCloud Drive subfolder and server account on both devices. Export a test song and verify both audio files, approved lyrics and offset on the second device. Verify selective sync, offline behavior and a read-only folder. Confirm local cleanup leaves the shared copy intact.
- Review model redistribution terms, microphone and storage disclosures, and the public privacy policy before release. Keep private account details out of screenshots and review notes.
