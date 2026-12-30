import XCTest
import AVFoundation
@testable import OpenPod

final class StorageChecks:XCTestCase {
    func testShortcutLookup() throws {
        let stations = ["Barba Radio", "Barba Radio Deutschpop"]
        XCTAssertEqual(try ShortcutLookup.match(stations,"barba radio") { $0 }, stations[0])
        XCTAssertEqual(try ShortcutLookup.match(stations,"Deutschpop") { $0 }, stations[1])
        XCTAssertThrowsError(try ShortcutLookup.match(stations,"Barba") { $0 })
        XCTAssertThrowsError(try ShortcutLookup.match(stations,"missing") { $0 })
        XCTAssertEqual(try ShortcutLookup.match(["Golden Hour"],"golden hour") { $0 }, "Golden Hour")
    }
    func testStationCapture() throws {
        let sample = StationSample()
        let url = try XCTUnwrap(URL(string:"https://example.invalid/radio"))
        let first = sample.begin(url)
        let second = sample.begin(url)
        defer { sample.end(second) }
        sample.append(Data([0]),first)
        XCTAssertTrue(sample.snapshot(second).isEmpty)
        let tour = try XCTUnwrap(Bundle.main.url(forResource:"Tour",withExtension:"bundle"))
        let audio = try Data(contentsOf:tour.appendingPathComponent("demo-1.mp3"))
        sample.append(Data(audio.dropFirst(1739).prefix(250000)),second)
        let decoded = try XCTUnwrap(PodDecodeRadio(sample.snapshot(second)))
        XCTAssertGreaterThanOrEqual(decoded.frameLength,96000)
        sample.end(second)
        XCTAssertNil(sample.token(for:url))
        XCTAssertTrue(sample.snapshot(second).isEmpty)
    }

    @MainActor func testDeliveryAndBackup() async throws {
        let s = Server.demo, m = Media.shared, p = Options.store
        let tracks = try await s.allSongs()
        let song = try XCTUnwrap(tracks.first { !m.saved(s,$0) && !FileManager.default.fileExists(atPath:m.file(s,$0,true).path) })
        let keys = ["cacheAudio","waitForCache","localPlayback"]
        let previous = keys.map { p.object(forKey:$0) }
        let temp = m.file(s,song,true)
        defer {
            for (key,value) in zip(keys,previous) { p.set(value,forKey:key) }
            try? m.remove(s,song)
            try? FileManager.default.removeItem(at:temp)
            try? FileManager.default.removeItem(at:temp.deletingPathExtension().appendingPathExtension("json"))
        }
        for key in keys { p.set(false,forKey:key) }
        XCTAssertEqual(m.stream(s,song).scheme,"https")
        p.set(true,forKey:"cacheAudio")
        p.set(true,forKey:"waitForCache")
        let item = try await m.playbackItem(s,song)
        XCTAssertEqual((item.asset as? AVURLAsset)?.url,temp)
        let playable = try await item.asset.load(.isPlayable)
        XCTAssertTrue(playable)
        p.set(false,forKey:"waitForCache")
        XCTAssertEqual(m.stream(s,song),temp)
        p.set(false,forKey:"cacheAudio")
        XCTAssertFalse(m.stream(s,song).isFileURL)
        try m.keep(s,song)
        defer { try? m.unkeep(s,song) }
        XCTAssertEqual(m.stream(s,song),m.kept(s,song))
        XCTAssertTrue(m.keptSongs(s).contains { $0.id == song.id })
        XCTAssertFalse(m.saved(s,song))
        try m.unkeep(s,song)
        try await m.save(s,song)
        let original = m.file(s,song,false)
        XCTAssertEqual(m.stream(s,song),original)
        XCTAssertTrue(try Data(contentsOf:original) == Data(contentsOf:temp))
        let doc = try PersonalDocument(server:s,player:Player.shared)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with:doc.data) as? [String:Any])
        let files = try XCTUnwrap(json["downloads"] as? [[String:Any]])
        XCTAssertTrue(files.contains { $0["file"] as? String == original.lastPathComponent })
        XCTAssertFalse(String(decoding:doc.data,as:UTF8.self).contains(Server.demoAddress))
    }
}

final class CloudChecks:XCTestCase {
    @MainActor func testSend() async throws {try await transfer("send")}
    @MainActor func testReceive() async throws {try await transfer("receive")}
    @MainActor private func transfer(_ role:String) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["POD_CLOUD_TEST"] == role)
        let server = try Server("https://example.invalid","sync-check-11c","unused")
        let radio = RadioFavorites.shared
        let cloud = NSUbiquitousKeyValueStore.default
        radio.use(server)
        radio.setSync(true)
        defer { radio.setSync(false);radio.use(nil) }
        guard radio.syncing else { XCTFail(radio.warning);return }
        if role == "send" {
            if !radio.ids.contains("qa11") { radio.toggle("qa11") }
            radio.save(RadioSong(title:"QA11",artist:"Demo",station:"QA11"))
            cloud.synchronize()
            try await Task.sleep(for:.seconds(12))
        } else {
            for _ in 0..<45 {
                if radio.ids.contains("qa11") && radio.songs.contains(where:{$0.title == "QA11"}) {
                    radio.setSync(false)
                    cloud.removeObject(forKey:"radio.v1."+server.scope)
                    cloud.synchronize()
                    return
                }
                try await Task.sleep(for:.seconds(2))
            }
            XCTFail("No cross-device arrival within 90 seconds")
        }
    }
}
