# Publishing compatible karaoke models

The iPhone downloads assets on request. The packaging tool is only for release maintainers. It never needs a music library or Navidrome login.

1. Review the upstream commit, license and attribution for each model. Keep the two upstream repository names, model directory names, tensor formats, sample rates and file layouts compatible with the installed client.
2. In `package_models.py`, pin the new upstream commit and increment the integer version for each changed model. Keep the version of an unchanged model. Do not reuse a version for different bytes. For a new file layout or processor, ship a compatible client first.
3. Run `python3 Tools/package_models.py /path/to/Inst.mlpackage /path/to/Wav2Vec2CTC.mlmodelc /path/to/empty-output`. The output contains two stored ZIPs, license notices, a catalog and a checksum list. Do not recompress the ZIPs. The file offsets and hashes must match the published bytes.
4. Verify the checksums, review the ZIP entries and test each updated model. Create a GitHub release tagged `karaoke-models-vN.0` for integer version N in `gruenwelt/open-pod`. Attach the model assets, license notices, catalog and checksums. Keep earlier releases available, including the version still referenced by an unchanged model. Leave the app’s latest release designation alone.
5. Download the assets anonymously and compare the SHA-256 digests. Publish `karaoke-models.json` at the root of `gruenwelt/open-pod.de` only after verifying the release. Confirm the live file at https://open-pod.de/karaoke-models.json matches the release catalog.
6. Verify the Update buttons in the preview, test both successful and interrupted installs, then test offline use. The app only accepts newer versions. To revert an installed model, publish the known-good bytes with a higher version number.

The checked-in `OpenPod/karaoke-models.json` is the baseline for fresh installs and pre-catalog v1 models. Keep it available for older clients. The website can advertise compatible updates independently. The app constructs GitHub and Hugging Face URLs itself, checks the entire ZIP and each model file, and runs an input/output compatibility check before activating a new version.

## Optional lyric models

Whisper Turbo and Qwen3 use GitHub Releases and the website catalog. Their v1 supplemental catalog and checksums are karaoke-lyrics-models.json and Lyrics-SHA256SUMS.txt. The website serves the combined file as karaoke-models.json. To reproduce their catalog entries, append the local Turbo and Qwen Core ML directories to the packaging command above. Keep the generated archives outside the repository. Preserve the exact filenames and tensor layouts when publishing compatible updates. A change to the tokenizer source or model architecture requires a client update.
