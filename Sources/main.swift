import Foundation
import Photos
import CoreLocation

// photos-export — exports the originals of an Apple Photos library to disk,
// mirroring the folder/album structure. See README.md.

func printUsage() {
    print("""
    photos-export \(toolVersion)

    Gebruik: photos-export <doelmap> [opties]

    Exporteert alle foto's uit Apple Foto's als origineel bestand (volle resolutie, eigen
    formaat zoals HEIC/JPEG/RAW) en bouwt de map- en albumstructuur van Foto's na.
    Onderbroken? Start hetzelfde commando opnieuw: wat klaar is wordt overgeslagen.

    Zonder opties krijg je:
      - alleen foto's, Live Photos als foto (zonder .mov)
      - in de hoofdmap alleen foto's die in geen enkel album staan
      - metadata behouden en aangevuld vanuit Foto's
      - 4 downloads tegelijk, tot 16 nieuwe pogingen per bestand

    WAT EXPORTEREN                (standaard → met de optie)
      --include-videos            alleen foto's          → ook video's
      --include-live-videos       Live Photo zonder .mov → met .mov ernaast
      --include-hidden            verborgen overslaan    → ook verborgen foto's
      --include-shared            gedeelde albums overslaan → ook, in map "Gedeelde albums"
                                                              (door Apple verkleind)
      --include-smart-albums      slimme albums overslaan → ook als map

    HOOFDMAP                      (standaard → met de optie)
      --no-clean-root             alleen foto's zonder album → alle foto's

    METADATA                      kies er één; zonder optie geldt de standaard
      (standaard)                 behouden en aangevuld (datum, locatie, titel,
                                  bijschrift, trefwoorden, favoriet)
      --no-metadata               behouden zoals het is; niets toegevoegd
      --strip-metadata            alles verwijderen, behalve oriëntatie en kleurprofiel
                                  (RAW en video blijven ongewijzigd)

      Alleen bij de standaard:    (standaard → met de optie)
      --sidecar                   aanvulling in de foto  → in apart .xmp-bestand
      --no-photos-metadata        titels/bijschriften/trefwoorden uit Foto's → niet ophalen

    DOWNLOADS EN POGINGEN         standaard   toegestaan
      -j, --jobs N                4           1–16     gelijktijdige downloads
      --retries N                 16          0–256    nieuwe pogingen na een fout
                                                       (0 = maar één poging)
      --stall-timeout SEC         600         ≥ 30     seconden zonder voortgang
                                                       voordat een download opnieuw begint

    OVERIG
      -n, --dry-run               alleen tonen wat er zou gebeuren, niets schrijven
      -h, --help                  deze hulp
      -V, --version               versie tonen
    """)
}

func parseOptions() -> Options {
    var o = Options()
    let args = Array(CommandLine.arguments.dropFirst())
    func fail(_ m: String) -> Never {
        FileHandle.standardError.write("Fout: \(m)\n\n".data(using: .utf8)!)
        printUsage()
        exit(2)
    }
    var i = 0
    func value(_ name: String) -> String {
        i += 1
        guard i < args.count else { fail("\(name) verwacht een waarde") }
        return args[i]
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "-n", "--dry-run": o.dryRun = true
        case "-j", "--jobs":
            guard let n = Int(value(a)), (1...16).contains(n) else { fail("--jobs moet tussen 1 en 16 liggen") }
            o.jobs = n
        case "--include-videos": o.includeVideos = true
        case "--include-live-videos": o.includeLiveVideos = true
        case "--no-clean-root": o.cleanRoot = false
        case "--strip-metadata": o.stripMetadata = true
        case "--include-shared": o.includeShared = true
        case "--include-hidden": o.includeHidden = true
        case "--include-smart-albums": o.includeSmartAlbums = true
        case "--no-photos-metadata": o.photosMetadata = false
        case "--no-metadata": o.writeMetadata = false
        case "--sidecar": o.forceSidecar = true
        case "--retries":
            guard let n = Int(value(a)), (0...256).contains(n) else { fail("--retries moet tussen 0 en 256 liggen") }
            o.retries = n
        case "--stall-timeout":
            guard let n = Double(value(a)), n >= 30 else { fail("--stall-timeout moet minstens 30 zijn") }
            o.stallTimeout = n
        case "-h", "--help": printUsage(); exit(0)
        case "-V", "--version": print("photos-export \(toolVersion)"); exit(0)
        default:
            if a.hasPrefix("-") { fail("onbekende optie \(a)") }
            if o.destination != nil { fail("meer dan één doelmap opgegeven") }
            o.destination = URL(fileURLWithPath: (a as NSString).expandingTildeInPath).standardizedFileURL
        }
        i += 1
    }
    if o.destination == nil { fail("geen doelmap opgegeven") }
    if o.stripMetadata && !o.writeMetadata { fail("--strip-metadata en --no-metadata gaan niet samen") }
    if o.stripMetadata && o.forceSidecar { fail("--strip-metadata en --sidecar gaan niet samen") }
    return o
}

// Hidden developer check: photos-export --selftest-metadata <image>
// Adds test metadata to a copy of <image> and prints what the file contains afterwards.
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--selftest-metadata" {
    let src = URL(fileURLWithPath: CommandLine.arguments[2])
    let copy = src.deletingPathExtension().appendingPathExtension("selftest." + src.pathExtension)
    try? FileManager.default.removeItem(at: copy)
    try! FileManager.default.copyItem(at: src, to: copy)
    var f = PhotoFacts()
    f.date = Date(timeIntervalSince1970: 1_700_000_000)
    f.location = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 52.3731, longitude: 4.8926),
                            altitude: 3, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date())
    f.favorite = true
    f.title = "Testtitel é"
    f.caption = "Bijschrift met ümlaut"
    f.keywords = ["Amsterdam", "test"]
    print("changes before:", MetadataWriter.changes(for: copy, facts: f))
    print("outcome:", try! MetadataWriter.apply(to: copy, facts: f, forceSidecar: false))
    print("changes after (should be empty):", MetadataWriter.changes(for: copy, facts: f).isEmpty)
    print("output:", copy.path)
    exit(0)
}

// Hidden developer check: photos-export --selftest-strip <image>
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--selftest-strip" {
    let src = URL(fileURLWithPath: CommandLine.arguments[2])
    let copy = src.deletingPathExtension().appendingPathExtension("stripped." + src.pathExtension)
    try? FileManager.default.removeItem(at: copy)
    try! FileManager.default.copyItem(at: src, to: copy)
    print("outcome:", MetadataWriter.strip(copy), "output:", copy.path)
    exit(0)
}

let opts = parseOptions()
let dest = opts.destination!
let console = Console.shared
let fm = FileManager.default
let stateDir = dest.appendingPathComponent(stateDirName)
let tmpDir = stateDir.appendingPathComponent("tmp")
let namesURL = stateDir.appendingPathComponent("names.json")

console.log("📷 Apple Foto's export → \(dest.path)\(opts.dryRun ? "  (proefdraai)" : "")")

// Log file (not during a dry run: that writes nothing)
let logURL = stateDir.appendingPathComponent("export.log")
if !opts.dryRun {
    do {
        try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try console.attachLogFile(logURL)
    } catch {
        console.log("❌ Kan niet schrijven naar \(dest.path): \(error.localizedDescription)")
        exit(1)
    }
    console.fileOnly("""

    ════════════════════════════════════════════════════════════════════════
    Export gestart (photos-export \(toolVersion))
    Commando: \(CommandLine.arguments.joined(separator: " "))
    """)
    console.captureSystemMessages()
}

// 1. Access to the Photos library
var auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
if auth == .notDetermined { auth = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
guard auth == .authorized || auth == .limited else {
    console.error("""
    ❌ Geen toegang tot de fotobibliotheek.
       Ga naar Systeeminstellingen › Privacy en beveiliging › Foto's en geef je terminal-app
       (bijv. Terminal of iTerm) toegang. Start de tool daarna opnieuw.
    """)
    exit(1)
}

// 2. Folder / album structure
console.status("Albums lezen…")
let (albums, folderCount) = collectAlbums(opts)
let fetchOpts = assetFetchOptions(opts)

var albumDirsByAsset: [String: [String]] = [:]
var albumAssets: [[PHAsset]] = []
var albumCounts: [String: Int] = [:]
for (i, album) in albums.enumerated() {
    console.status("Albums lezen… \(i + 1)/\(albums.count)")
    var list: [PHAsset] = []
    PHAsset.fetchAssets(in: album.collection, options: fetchOpts).enumerateObjects { a, _, _ in
        list.append(a)
        albumDirsByAsset[a.localIdentifier, default: []].append(album.dir)
    }
    albumAssets.append(list)
    albumCounts[album.dir] = list.count
}

// 3. All pictures in the library (+ shared-album pictures that are not in the library)
var ordered: [PHAsset] = []
var seen = Set<String>()
PHAsset.fetchAssets(with: fetchOpts).enumerateObjects { a, _, _ in
    ordered.append(a)
    seen.insert(a.localIdentifier)
}
let libraryCount = ordered.count
for list in albumAssets {
    for a in list where !seen.contains(a.localIdentifier) {
        ordered.append(a)
        seen.insert(a.localIdentifier)
    }
}

// 4. Plan: which file goes where (names are remembered between runs)
var savedNames: [String: String] = [:]
if let d = try? Data(contentsOf: namesURL), let m = try? JSONDecoder().decode([String: String].self, from: d) {
    savedNames = m
}
let registry = NameRegistry(map: savedNames)

var jobs: [AssetJob] = []
var rootCount = 0, inAlbumCount = 0, noOriginal = 0, filesTotal = 0, filesPending = 0, alreadyDone = 0
var bytesPending: Int64 = 0        // each original once
var bytesAllCopies: Int64 = 0      // every album copy counted
var icloudBytes: Int64 = 0, icloudFiles = 0, localUnknown = 0
for (i, asset) in ordered.enumerated() {
    if i % 250 == 0 { console.status("Bibliotheek analyseren… \(i)/\(ordered.count)") }
    let id = asset.localIdentifier
    let dirs: [String]
    if let d = albumDirsByAsset[id] {
        dirs = opts.cleanRoot ? d : [""] + d
        inAlbumCount += 1
    } else {
        dirs = [""]
        rootCount += 1
    }

    let originals = originalResources(of: asset, includeLiveVideo: opts.includeLiveVideos)
    if originals.isEmpty { noOriginal += 1; continue }

    var resourceJobs: [ResourceJob] = []
    var pendingHere = false
    for (resource, kind) in originals {
        let filename = sanitizeName(resource.originalFilename, fallback: "foto")
        let targets = dirs.map { registry.path(key: "\(id)|\(kind)|\($0)", dir: $0, filename: filename) }
        let pending = targets.filter { !fm.fileExists(atPath: dest.appendingPathComponent($0).path) }
        filesTotal += targets.count
        filesPending += pending.count
        let size = resourceSize(resource)
        if !pending.isEmpty {
            bytesPending += size
            bytesAllCopies += size * Int64(pending.count)
            pendingHere = true
            switch resourceIsLocal(resource) {
            case .some(false): icloudBytes += size; icloudFiles += 1
            case .none: localUnknown += 1
            default: break
            }
        }
        resourceJobs.append(ResourceJob(resource: resource, size: size, targets: targets))
    }
    if pendingHere { jobs.append(AssetJob(asset: asset, resources: resourceJobs)) } else { alreadyDone += 1 }
}
console.endStatus()

console.log("""

  Mappen in Foto's:        \(folderCount)
  Albums:                  \(albums.count)
  Foto's in bibliotheek:   \(libraryCount)\(ordered.count > libraryCount ? " (+\(ordered.count - libraryCount) uit gedeelde albums)" : "")
    waarvan in album(s):   \(inAlbumCount)
    waarvan zonder album:  \(rootCount)\(opts.cleanRoot ? "  → hoofdmap" : "")\(opts.cleanRoot ? "" : "\n  Hoofdmap:                alle \(ordered.count) foto's (--no-clean-root)")
  Bestanden totaal:        \(filesTotal)  (foto's in meerdere albums tellen per album)
  Al geëxporteerd:         \(alreadyDone) foto's
  Nog te doen:             \(jobs.count) foto's, \(filesPending) bestanden
""", .stats)

// Storage estimate
let volume = volumeInfo(for: dest)
let diskNeeded = volume.cloning ? bytesPending : bytesAllCopies
let fb = { (b: Int64) in fmtBytes(Double(b)) }
var storage = "\n  Opslag\(volume.name.map { " (schijf \"\($0)\")" } ?? "")\n"
storage += "    Benodigde schijfruimte:   \(fb(diskNeeded))"
if bytesAllCopies > bytesPending {
    storage += volume.cloning
        ? "  (kopieën in extra albums kosten op deze APFS-schijf geen ruimte; zonder APFS: \(fb(bytesAllCopies)))"
        : "  (incl. \(fb(bytesAllCopies - bytesPending)) voor kopieën in extra albums; deze schijf ondersteunt geen APFS-clones)"
}
storage += "\n    Vrij op schijf:           \(volume.free.map(fb) ?? "onbekend")"
if let free = volume.free {
    storage += free >= diskNeeded + 1_000_000_000 ? "  ✓ genoeg" : "  ⚠️  TE WEINIG (\(fb(diskNeeded + 1_000_000_000 - free)) tekort)"
}
storage += "\n    Te downloaden uit iCloud: "
if localUnknown > 0 && icloudFiles == 0 {
    storage += "onbekend (macOS geeft dit niet door)"
} else {
    storage += "\(fb(icloudBytes))  (\(icloudFiles) originelen staan alleen in iCloud)"
    if localUnknown > 0 { storage += ", van \(localUnknown) bestanden onbekend" }
    storage += "\n    Al op deze Mac:           \(fb(bytesPending - icloudBytes))"
}
if icloudBytes > 0 {
    storage += "\n    Let op: Foto's kan gedownloade originelen ook tijdelijk in de bibliotheek bewaren;"
    storage += "\n    houd op de schijf met je Foto's-bibliotheek extra ruimte vrij."
}
console.log(storage, .stats)
if noOriginal > 0 { console.warn("  ⚠️  \(noOriginal) foto's zonder downloadbaar origineel worden overgeslagen.") }

if opts.dryRun {
    console.log("\nAlbumstructuur:")
    for a in albums { console.log("  \(a.dir)/  (\(albumCounts[a.dir] ?? 0))") }
    console.log("  [hoofdmap]  (\(opts.cleanRoot ? rootCount : ordered.count))")
    console.log("\nProefdraai: er is niets geschreven.")
    exit(0)
}

// 5. Prepare destination
do {
    try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    try JSONEncoder().encode(registry.map).write(to: namesURL, options: .atomic)
} catch {
    console.error("❌ Kan niet schrijven naar \(dest.path): \(error.localizedDescription)")
    exit(1)
}
cleanupLeftovers(dest: dest, tmpDir: tmpDir)
for a in albums { try? fm.createDirectory(at: dest.appendingPathComponent(a.dir), withIntermediateDirectories: true) }

if let free = volume.free, free < diskNeeded + 1_000_000_000 {
    console.warn("⚠️  Mogelijk te weinig ruimte: \(fmtBytes(Double(free))) vrij, \(fmtBytes(Double(diskNeeded))) nodig.")
}

if jobs.isEmpty {
    console.log("✅ Alles is al geëxporteerd.", .stats)
    exit(0)
}

var extras: [String: PhotoFacts] = [:]
if opts.writeMetadata && !opts.stripMetadata && opts.photosMetadata {
    console.status("Titels, bijschriften en trefwoorden ophalen uit Foto's…")
    extras = fetchPhotosExtras(console: console)
    console.endStatus()
    if !extras.isEmpty { console.log("  \(extras.count) foto's hebben een titel, bijschrift of trefwoorden in Foto's.", .stats) }
}
if opts.writeMetadata && !opts.stripMetadata && MetadataWriter.exiftoolPath == nil {
    console.warn("  ℹ️  exiftool niet gevonden: metadata wordt via ImageIO toegevoegd (RAW-bestanden krijgen een .xmp).")
}

// 6. Export
let stop = Flag()
signal(SIGINT, SIG_IGN)
let sigSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
sigSource.setEventHandler {
    if stop.set() {
        console.endStatus()
        console.warn("⏹  Direct gestopt. Start hetzelfde commando opnieuw om te hervatten.")
        exit(130)
    }
    console.warn("⏸  Stoppen na de lopende downloads… (nogmaals Ctrl-C om direct te stoppen)")
}
sigSource.resume()

let activityToken = ProcessInfo.processInfo.beginActivity(
    options: [.idleSystemSleepDisabled, .userInitiated], reason: "Foto's exporteren")

let progress = ProgressTracker(totalItems: jobs.count, totalBytes: bytesPending)
let ctx = ExportContext(opts: opts, dest: dest, tmpDir: tmpDir, progress: progress, extras: extras,
                        console: console, stop: stop)

var ticks = 0
let renderTimer = DispatchSource.makeTimerSource(queue: .global())
renderTimer.schedule(deadline: .now(), repeating: 0.25)
renderTimer.setEventHandler {
    let line = progress.line(width: console.terminalWidth())
    if console.isTTY { console.status(line) } else {
        ticks += 1
        if ticks % 120 == 0 { console.log(line) }   // every 30 s when output is not a terminal
    }
}
renderTimer.resume()

let queue = JobQueue(jobs)
await withTaskGroup(of: Void.self) { group in
    for _ in 0..<opts.jobs {
        group.addTask {
            while !stop.isSet, let job = queue.next() {
                await process(job, ctx: ctx)
            }
        }
    }
}

renderTimer.cancel()
console.status(progress.line(width: console.terminalWidth()))
console.endStatus()
ProcessInfo.processInfo.endActivity(activityToken)
try? fm.removeItem(at: tmpDir)

// 7. Summary
let elapsed = progress.elapsed
let ok = progress.doneItems - progress.failedItems
console.log("""

\(stop.isSet ? "⏸  Onderbroken" : (progress.failedItems == 0 ? "✅ Klaar" : "⚠️  Klaar met fouten")) na \(fmtDuration(elapsed))
  Geëxporteerd:  \(ok) foto's (\(progress.exportedFiles) bestanden), \(fmtBytes(progress.transferred)) (gem. \(fmtBytes(progress.transferred / max(elapsed, 1)))/s)
  Mislukt:       \(progress.failedItems)
  Nog te doen:   \(jobs.count - progress.doneItems)
  Waarschuwingen: \(console.warnings), fouten: \(console.errors)
""", .stats)
if progress.failedItems > 0 || stop.isSet {
    console.log("  Start hetzelfde commando opnieuw om verder te gaan / mislukte foto's opnieuw te proberen.", .stats)
}
console.log("  Logbestand: \(logURL.path)")
exit(progress.failedItems > 0 ? 1 : 0)
