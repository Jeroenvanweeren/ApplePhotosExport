import Foundation
import Photos
import CoreLocation

let stateDirName = ".photos-export"
let partialSuffix = ".photosexport-partial"

// MARK: - Options

struct Options {
    var destination: URL?
    var dryRun = false
    var includeVideos = false
    var includeLiveVideos = false   // also the .mov of Live Photos
    var cleanRoot = true            // photos in an album are not repeated in the root folder
    var stripMetadata = false       // remove all metadata instead of completing it
    var includeShared = false
    var includeHidden = false
    var includeSmartAlbums = false
    var jobs = 4
    var photosMetadata = true
    var writeMetadata = true
    var forceSidecar = false
    var retries = 16                // retries after the first attempt (0 = none)
    var stallTimeout: TimeInterval = 600
}

enum ExportError: LocalizedError {
    case stalled(TimeInterval)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .stalled(let s): return "download staat al \(Int(s)) s stil (iCloud reageert niet)"
        case .io(let m): return m
        }
    }
}

// MARK: - Plan

struct AlbumInfo {
    let dir: String               // relative path on disk, e.g. "Reizen/Italië 2024"
    let collection: PHAssetCollection
}

final class ResourceJob {
    let resource: PHAssetResource
    let size: Int64
    let targets: [String]          // relative file paths (one per album)
    init(resource: PHAssetResource, size: Int64, targets: [String]) {
        self.resource = resource; self.size = size; self.targets = targets
    }
}

final class AssetJob {
    let asset: PHAsset
    let resources: [ResourceJob]
    init(asset: PHAsset, resources: [ResourceJob]) { self.asset = asset; self.resources = resources }
}

/// Keeps file names stable between runs, so an interrupted export resumes with the same names.
final class NameRegistry {
    private(set) var map: [String: String]
    private var used: [String: Set<String>] = [:]

    init(map: [String: String]) {
        self.map = map
        for p in map.values {
            let (d, n) = NameRegistry.split(p)
            used[d, default: []].insert(n.lowercased())
        }
    }

    func path(key: String, dir: String, filename: String) -> String {
        if let p = map[key] { return p }
        let ns = filename as NSString
        let base = ns.deletingPathExtension, ext = ns.pathExtension
        var candidate = filename, n = 2
        while used[dir, default: []].contains(candidate.lowercased()) {
            candidate = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            n += 1
        }
        used[dir, default: []].insert(candidate.lowercased())
        let p = dir.isEmpty ? candidate : dir + "/" + candidate
        map[key] = p
        return p
    }

    static func split(_ p: String) -> (String, String) {
        guard let r = p.range(of: "/", options: .backwards) else { return ("", p) }
        return (String(p[..<r.lowerBound]), String(p[r.upperBound...]))
    }
}

func assetFetchOptions(_ o: Options) -> PHFetchOptions {
    let f = PHFetchOptions()
    f.includeHiddenAssets = o.includeHidden
    f.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
    f.predicate = o.includeVideos
        ? NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        : NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
    return f
}

/// Walks folders and albums exactly as they appear in the Photos sidebar.
func collectAlbums(_ o: Options) -> (albums: [AlbumInfo], folders: Int) {
    var albums: [AlbumInfo] = []
    var folders = 0

    func walk(_ result: PHFetchResult<PHCollection>, parent: String, used: inout Set<String>) {
        for i in 0..<result.count {
            let c = result.object(at: i)
            let base = sanitizeName(c.localizedTitle ?? "", fallback: "Naamloos")
            if let list = c as? PHCollectionList {
                folders += 1
                let path = parent.isEmpty ? uniqueName(base, in: &used) : parent + "/" + uniqueName(base, in: &used)
                var childUsed = Set<String>()
                walk(PHCollection.fetchCollections(in: list, options: nil), parent: path, used: &childUsed)
            } else if let ac = c as? PHAssetCollection {
                let include = ac.assetCollectionType == .album
                    || (o.includeSmartAlbums && ac.assetCollectionType == .smartAlbum)
                if include {
                    let name = uniqueName(base, in: &used)
                    albums.append(AlbumInfo(dir: parent.isEmpty ? name : parent + "/" + name, collection: ac))
                }
            }
        }
    }

    var rootUsed: Set<String> = [stateDirName]
    walk(PHCollectionList.fetchTopLevelUserCollections(with: nil), parent: "", used: &rootUsed)

    if o.includeShared {
        let sharedRoot = uniqueName("Gedeelde albums", in: &rootUsed)
        var used = Set<String>()
        let shared = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumCloudShared, options: nil)
        for i in 0..<shared.count {
            let ac = shared.object(at: i)
            let name = uniqueName(sanitizeName(ac.localizedTitle ?? "", fallback: "Naamloos"), in: &used)
            albums.append(AlbumInfo(dir: sharedRoot + "/" + name, collection: ac))
        }
    }
    return (albums, folders)
}

/// The original file(s) of an asset. Never the Live Photo video (.pairedVideo) and never an edited render.
func originalResources(of asset: PHAsset, includeLiveVideo: Bool) -> [(resource: PHAssetResource, kind: String)] {
    let rs = PHAssetResource.assetResources(for: asset)
    var out: [(PHAssetResource, String)] = []
    if asset.mediaType == .video {
        if let r = rs.first(where: { $0.type == .video }) ?? rs.first(where: { $0.type == .fullSizeVideo }) {
            out.append((r, "main"))
        }
    } else {
        if let r = rs.first(where: { $0.type == .photo }) ?? rs.first(where: { $0.type == .fullSizePhoto }) {
            out.append((r, "main"))
        }
        // RAW+JPEG pairs: the second original
        if let r = rs.first(where: { $0.type == .alternatePhoto }) { out.append((r, "alt")) }
        // Live Photo video (original, not an edited version); only on request
        if includeLiveVideo, let r = rs.first(where: { $0.type == .pairedVideo }) { out.append((r, "live")) }
    }
    return out
}

func resourceSize(_ r: PHAssetResource) -> Int64 {
    (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
}

/// Whether the original is stored on this Mac (false = only in iCloud). nil if macOS does not say.
func resourceIsLocal(_ r: PHAssetResource) -> Bool? {
    guard r.responds(to: Selector(("isLocallyAvailable"))) else { return nil }
    return (r.value(forKey: "locallyAvailable") as? NSNumber)?.boolValue
}

/// Free space and clone support of the volume the destination is (or will be) on.
func volumeInfo(for url: URL) -> (free: Int64?, cloning: Bool, name: String?) {
    var u = url
    while !FileManager.default.fileExists(atPath: u.path) && u.path != "/" { u.deleteLastPathComponent() }
    let v = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                            .volumeSupportsFileCloningKey, .volumeLocalizedNameKey])
    return (v?.volumeAvailableCapacityForImportantUsage, v?.volumeSupportsFileCloning ?? false, v?.volumeLocalizedName)
}

// MARK: - Titles / captions / keywords (not available through PhotoKit, so read via Photos scripting)

func fetchPhotosExtras(console: Console) -> [String: PhotoFacts] {
    let script = """
    const P = Application('Photos');
    const items = P.mediaItems;
    const ids = items.id(), names = items.name(), descs = items.description(), kws = items.keywords();
    const out = {};
    for (let i = 0; i < ids.length; i++) {
      const n = names[i], d = descs[i], k = kws[i];
      if ((n && n.length) || (d && d.length) || (k && k.length)) out[ids[i]] = {t: n || null, d: d || null, k: k || []};
    }
    JSON.stringify(out);
    """
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-l", "JavaScript", "-e", script]
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch {
        console.warn("⚠️  Kon Foto's niet bevragen voor titels/trefwoorden: \(error.localizedDescription)")
        return [:]
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
        let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        console.warn("⚠️  Titels/bijschriften/trefwoorden niet opgehaald (\(msg.isEmpty ? "onbekende fout" : msg)).\n    Sta 'Automatisering › Foto's' toe voor je terminal, of gebruik --no-photos-metadata.")
        return [:]
    }
    var result: [String: PhotoFacts] = [:]
    for (id, v) in json {
        var f = PhotoFacts()
        f.title = v["t"] as? String
        f.caption = v["d"] as? String
        f.keywords = v["k"] as? [String] ?? []
        result[id] = f
    }
    return result
}

// MARK: - Exporting

final class ExportContext: @unchecked Sendable {
    let opts: Options
    let dest: URL
    let tmpDir: URL
    let progress: ProgressTracker
    let extras: [String: PhotoFacts]
    let console: Console
    let stop: Flag

    init(opts: Options, dest: URL, tmpDir: URL, progress: ProgressTracker, extras: [String: PhotoFacts],
         console: Console, stop: Flag) {
        self.opts = opts; self.dest = dest; self.tmpDir = tmpDir; self.progress = progress
        self.extras = extras; self.console = console; self.stop = stop
    }
}

/// Downloads (from iCloud if needed) the original bytes of a resource to `url`.
func download(_ r: PHAssetResource, to url: URL, ctx: ExportContext, token: UUID) async throws {
    let activity = Activity()
    let progress = ctx.progress
    let timeout = ctx.opts.stallTimeout
    let opts = PHAssetResourceRequestOptions()
    opts.isNetworkAccessAllowed = true
    opts.progressHandler = { f in
        activity.touch()
        progress.update(token, fraction: f)
    }
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
        let once = Once()
        let watchdog = DispatchSource.makeTimerSource(queue: .global())
        watchdog.schedule(deadline: .now() + 15, repeating: 15)
        watchdog.setEventHandler {
            if activity.idle > timeout {
                once.run { watchdog.cancel(); c.resume(throwing: ExportError.stalled(timeout)) }
            }
        }
        watchdog.resume()
        PHAssetResourceManager.default().writeData(for: r, toFile: url, options: opts) { error in
            once.run {
                watchdog.cancel()
                if let error { c.resume(throwing: error) } else { c.resume() }
            }
        }
    }
}

func exportResource(_ job: ResourceJob, asset: PHAsset, ctx: ExportContext) async throws {
    let fm = FileManager.default
    let todo = job.targets.filter { !fm.fileExists(atPath: ctx.dest.appendingPathComponent($0).path) }
    if todo.isEmpty { return }

    let ext = (job.resource.originalFilename as NSString).pathExtension
    let tmp = ctx.tmpDir.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
    let token = ctx.progress.begin(size: job.size)
    var ok = false
    defer {
        ctx.progress.end(token, success: ok, files: todo.count)
        try? fm.removeItem(at: tmp)
    }

    try await download(job.resource, to: tmp, ctx: ctx, token: token)

    // Add metadata that only lives in the Photos database (date/location edits, title, keywords, ...)
    var sidecar: Data?
    let isImage = [.photo, .fullSizePhoto, .alternatePhoto].contains(job.resource.type)
    if ctx.opts.stripMetadata && isImage {
        switch MetadataWriter.strip(tmp) {
        case .stripped: break
        case .raw:
            ctx.console.warn("⚠️  Metadata niet verwijderd uit \(job.targets.first ?? job.resource.originalFilename): RAW-bestanden worden niet aangepast")
        case .failed:
            ctx.console.warn("⚠️  Metadata niet verwijderd uit \(job.targets.first ?? job.resource.originalFilename): formaat niet ondersteund")
        }
    } else if ctx.opts.writeMetadata && !ctx.opts.stripMetadata && isImage {
        var facts = ctx.extras[asset.localIdentifier] ?? PhotoFacts()
        facts.date = asset.creationDate
        facts.location = asset.location
        facts.favorite = asset.isFavorite
        do {
            if case .sidecar(let d) = try MetadataWriter.apply(to: tmp, facts: facts, forceSidecar: ctx.opts.forceSidecar) {
                sidecar = d
            }
        } catch {
            ctx.console.warn("⚠️  Metadata niet toegevoegd aan \(job.targets.first ?? job.resource.originalFilename): \(error.localizedDescription)")
        }
    }

    // Place a copy in every album folder. On APFS this is a clone: no extra disk space.
    for rel in todo {
        let final = ctx.dest.appendingPathComponent(rel)
        try fm.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let sidecar { try sidecar.write(to: URL(fileURLWithPath: final.path + ".xmp"), options: .atomic) }
        let partial = final.path + partialSuffix
        unlink(partial)
        guard copyfile(tmp.path, partial, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE)) == 0 else {
            throw ExportError.io("kopiëren naar \(rel) mislukt: \(String(cString: strerror(errno)))")
        }
        if let date = asset.creationDate {
            try? fm.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: partial)
        }
        guard rename(partial, final.path) == 0 else {
            let msg = String(cString: strerror(errno))
            unlink(partial)
            throw ExportError.io("hernoemen naar \(rel) mislukt: \(msg)")
        }
    }
    ok = true
}

func describe(_ error: Error) -> String {
    let ns = error as NSError
    if error is ExportError { return error.localizedDescription }
    return "\(ns.localizedDescription) [\(ns.domain) \(ns.code)]"
}

func process(_ job: AssetJob, ctx: ExportContext) async {
    var success = true
    var bytes: Int64 = 0
    for rj in job.resources {
        bytes += rj.size
        var attempt = 0
        while true {
            attempt += 1
            do {
                try await exportResource(rj, asset: job.asset, ctx: ctx)
                break
            } catch {
                let name = rj.targets.first ?? rj.resource.originalFilename
                let attempts = ctx.opts.retries + 1
                if attempt >= attempts || ctx.stop.isSet {
                    success = false
                    ctx.console.error("❌ \(name): \(describe(error))  [id \(job.asset.localIdentifier), poging \(attempt)/\(attempts)]")
                    break
                }
                ctx.console.warn("↻  \(name): \(describe(error)) — nieuwe poging \(attempt)/\(ctx.opts.retries)")
                // pause 5 s, 10 s, 15 s, … up to 60 s
                try? await Task.sleep(nanoseconds: UInt64(min(attempt * 5, 60)) * 1_000_000_000)
            }
        }
    }
    ctx.progress.itemFinished(success: success, bytes: success ? 0 : bytes)
}

final class JobQueue: @unchecked Sendable {
    private let lock = NSLock()
    private let jobs: [AssetJob]
    private var index = 0
    init(_ jobs: [AssetJob]) { self.jobs = jobs }
    func next() -> AssetJob? {
        lock.lock(); defer { lock.unlock() }
        guard index < jobs.count else { return nil }
        index += 1
        return jobs[index - 1]
    }
}

/// Removes leftovers of an earlier interrupted run.
func cleanupLeftovers(dest: URL, tmpDir: URL) {
    let fm = FileManager.default
    try? fm.removeItem(at: tmpDir)
    try? fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    guard let e = fm.enumerator(atPath: dest.path) else { return }
    for case let rel as String in e {
        let last = (rel as NSString).lastPathComponent
        if rel.hasSuffix(partialSuffix) || last.hasPrefix(".meta-") {
            try? fm.removeItem(atPath: dest.appendingPathComponent(rel).path)
        }
    }
}
