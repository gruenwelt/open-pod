import UIKit
import AVFoundation
import CryptoKit

/// Shared cover art loader for the player, lock screen / CarPlay now playing
/// info and CarPlay lists. Cache keys ignore the per-request Subsonic salt so
/// the same artwork is reused across requests and kept for offline use.
@MainActor final class ArtworkLoader {
    static let shared = ArtworkLoader()
    private let images = NSCache<NSString,UIImage>()
    private var pending = [String:Task<UIImage?,Never>]()
    private let folder = URL.cachesDirectory.appending(path:"OpenPodArt",directoryHint:.isDirectory)

    private func identifier(_ song:Record,_ server:Server,_ size:Int) -> String {
        (song.coverArt ?? "local:" + song.id) + "|" + server.scope + "|" + String(size)
    }
    private func file(_ key:String) -> URL {
        let name = SHA256.hash(data:Data(key.utf8)).map { String(format:"%02x",$0) }.joined()
        return folder.appendingPathComponent(name)
    }
    func cached(_ song:Record,on server:Server,size:Int = 600) -> UIImage? {
        if let key = song.coverArt,key.hasPrefix("stationLogo."+server.scope+"."),
           let data = UserDefaults.standard.data(forKey:key) { return UIImage(data:data) }
        if server.isDemo, song.coverArt == "demo-radio" { return UIImage(contentsOfFile:DemoLibrary.art.path) }
        if server.isDemo, (song.coverArt ?? "").isEmpty,
           let name = ["Golden Hour":"GoldenHour","City Lights":"CityLights","Sea Glass":"SeaGlass"][song.label] {
            return UIImage(named:name)
        }
        let key = identifier(song,server,size)
        if let image = images.object(forKey:key as NSString) { return image }
        guard let data = try? Data(contentsOf:file(key)), let image = UIImage(data:data) else { return nil }
        images.setObject(image,forKey:key as NSString)
        return image
    }
    /// Loads server artwork, falling back to artwork embedded in a downloaded file.
    func image(for song:Record,on server:Server,size:Int = 600,local:URL? = nil) async -> UIImage? {
        let key = identifier(song,server,size)
        if let hit = cached(song,on:server,size:size) { return hit }
        if let running = pending[key] { return await running.value }
        let cover = song.coverArt
        if cover?.hasPrefix("stationLogo.") == true { return nil }
        let url = cover.flatMap { $0.isEmpty ? nil : server.url("getCoverArt",["id":$0,"size":String(size)]) }
        let task = Task<UIImage?,Never> { [weak self] in
            if let url, let data = await Self.fetch(url), let image = UIImage(data:data) {
                self?.store(image,data:data,key:key)
                return image
            }
            if let local, let image = await Self.embedded(from:local) {
                self?.store(image,data:image.jpegData(compressionQuality:0.86) ?? Data(),key:key)
                return image
            }
            return nil
        }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        return result
    }
    private func store(_ image:UIImage,data:Data,key:String) {
        images.setObject(image,forKey:key as NSString)
        guard !data.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            try data.write(to:file(key),options:.atomic)
        } catch {}
    }
    private nonisolated static func fetch(_ url:URL) async -> Data? {
        var request = URLRequest(url:url)
        request.timeoutInterval = 20
        guard let (data,response) = try? await URLSession.shared.data(for:request), !Task.isCancelled,
              (response as? HTTPURLResponse)?.statusCode ?? 0 == 200, !data.isEmpty else { return nil }
        return data
    }
    private nonisolated static func embedded(from url:URL) async -> UIImage? {
        let asset = AVURLAsset(url:url)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        for item in metadata where item.commonKey == AVMetadataKey.commonKeyArtwork {
            if let data = try? await item.load(.dataValue), let image = UIImage(data:data) { return image }
        }
        return nil
    }
}
