# Checks

Run `Tests/check.sh` on macOS with Xcode installed. It uses the bundled sample library and exercises local demo edits in two independent sessions.

For UI tests, install XcodeGen, run `xcodegen generate --spec checks.yml` at the repository root and open PodChecks.xcodeproj. The QA target uses its own bundle identifier. Use a fresh installation for the tour check. Run Website.testCover on a folded Duo, Website.testInside and Channel.testChannel on an unfolded Duo and Release.testStore on a standard iPhone. Run python3 Tests/library_checks.py to exercise the loopback server. Live station checks require a connected server.
