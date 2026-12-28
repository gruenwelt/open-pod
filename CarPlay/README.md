# CarPlay audio

Normal builds leave CarPlay disabled. The optional interface uses the same player and library actions as the Home Screen widget and Shortcuts.

1. Request CarPlay audio for the intended app ID through [Apple Developer](https://developer.apple.com/carplay/). Verify the profile includes `com.apple.developer.carplay-audio`.
2. Build the OpenPod scheme with `POD_CARPLAY=YES`. This selects the CarPlay scene manifest and entitlement on the app target only. Keep the network and audio keys in both property lists in sync.
3. Check that the signed app includes the entitlement and the scene delegate in the built Info.plist. Test connecting, disconnecting, audio interruptions, navigation, offline use and unavailable servers before distribution.

The unsigned configuration only validates compilation and packaging. It does not establish entitlement approval or in-car behavior.
