import Foundation
import ImageIO
import CoreLocation
import UniformTypeIdentifiers

/// What Apple Photos knows about a picture (may differ from what is inside the file,
/// e.g. after "Adjust Date & Time", "Adjust Location", or adding a title / keywords).
struct PhotoFacts {
    var date: Date?
    var location: CLLocation?
    var favorite = false
    var title: String?
    var caption: String?
    var keywords: [String] = []
}

/// Only the values that are missing from, or different in, the original file.
struct MetadataChanges {
    var dateTimeOriginal: String?
    var offsetTimeOriginal: String?
    var gps: (lat: Double, lon: Double, alt: Double?)?
    var title: String?
    var caption: String?
    var keywords: [String]?
    var rating: Int?

    var isEmpty: Bool {
        dateTimeOriginal == nil && gps == nil && title == nil && caption == nil && keywords == nil && rating == nil
    }
}

enum MetadataOutcome {
    case unchanged
    case embedded
    case sidecar(Data)
}

enum MetadataWriter {
    /// Formats ImageIO can rewrite losslessly (metadata only, no re-encoding).
    static let imageIOEmbeddable: Set<String> = ["public.jpeg", "public.heic", "public.heif", "public.tiff", "public.png"]

    /// Path to exiftool when installed (preferred writer: lossless and supports RAW formats).
    static let exiftoolPath: String? = {
        for p in ["/opt/homebrew/bin/exiftool", "/usr/local/bin/exiftool", "/usr/bin/exiftool"]
        where FileManager.default.isExecutableFile(atPath: p) { return p }
        return nil
    }()

    // MARK: Determine what needs to be added

    static func changes(for url: URL, facts: PhotoFacts) -> MetadataChanges {
        var c = MetadataChanges()
        let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        let props = src.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let xmp = src.flatMap { CGImageSourceCopyMetadataAtIndex($0, 0, nil) }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]

        func xmpString(_ path: String) -> String? {
            guard let xmp, let tag = CGImageMetadataCopyTagWithPath(xmp, nil, path as CFString),
                  let v = CGImageMetadataTagCopyValue(tag) else { return nil }
            if let s = v as? String { return s }
            // alt-text arrays (dc:title / dc:description) hold tags
            if let arr = v as? [CGImageMetadataTag], let first = arr.first,
               let s = CGImageMetadataTagCopyValue(first) as? String { return s }
            return nil
        }

        // Date taken
        if let date = facts.date {
            let fileOffset = (exif[kCGImagePropertyExifOffsetTimeOriginal] as? String).flatMap(parseOffset)
            var needs = true
            if let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
               let fileDate = exifFormatter(fileOffset ?? .current).date(from: s) {
                let diff = abs(fileDate.timeIntervalSince(date))
                if diff <= 1 {
                    needs = false
                } else if fileOffset == nil {
                    // Without an offset in the file the wall-clock time can legitimately be in another
                    // time zone. Differences of whole quarter hours up to 14h are treated as time-zone
                    // differences, not as a changed date.
                    let r = diff.truncatingRemainder(dividingBy: 900)
                    needs = !(diff <= 14 * 3600 && (r < 2 || r > 898))
                }
            }
            if needs {
                let tz = fileOffset ?? .current
                c.dateTimeOriginal = exifFormatter(tz).string(from: date)
                c.offsetTimeOriginal = offsetString(tz, at: date)
            }
        }

        // Location
        if let loc = facts.location, CLLocationCoordinate2DIsValid(loc.coordinate),
           !(loc.coordinate.latitude == 0 && loc.coordinate.longitude == 0) {
            func signed(_ v: CFString, _ ref: CFString, _ neg: String) -> Double? {
                guard let n = gps[v] as? Double else { return nil }
                return (gps[ref] as? String)?.uppercased() == neg ? -n : n
            }
            let lat = signed(kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef, "S")
            let lon = signed(kCGImagePropertyGPSLongitude, kCGImagePropertyGPSLongitudeRef, "W")
            if lat == nil || lon == nil
                || abs(lat! - loc.coordinate.latitude) > 0.0001 || abs(lon! - loc.coordinate.longitude) > 0.0001 {
                c.gps = (loc.coordinate.latitude, loc.coordinate.longitude,
                         loc.verticalAccuracy > 0 ? loc.altitude : nil)
            }
        }

        // Title, caption, keywords, favourite
        if let t = facts.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty,
           (iptc[kCGImagePropertyIPTCObjectName] as? String) != t, xmpString("dc:title") != t {
            c.title = t
        }
        if let d = facts.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty,
           (iptc[kCGImagePropertyIPTCCaptionAbstract] as? String) != d, xmpString("dc:description") != d {
            c.caption = d
        }
        if !facts.keywords.isEmpty {
            var existing = iptc[kCGImagePropertyIPTCKeywords] as? [String] ?? []
            if let xmp, let tag = CGImageMetadataCopyTagWithPath(xmp, nil, "dc:subject" as CFString),
               let arr = CGImageMetadataTagCopyValue(tag) as? [CGImageMetadataTag] {
                for t in arr { if let s = CGImageMetadataTagCopyValue(t) as? String, !existing.contains(s) { existing.append(s) } }
            }
            let missing = facts.keywords.filter { !existing.contains($0) }
            if !missing.isEmpty { c.keywords = existing + missing }
        }
        if facts.favorite, xmpString("xmp:Rating") == nil, iptc[kCGImagePropertyIPTCStarRating] == nil {
            c.rating = 5
        }
        return c
    }

    // MARK: Apply

    /// Adds missing metadata to `url` in place (lossless). Falls back to an XMP sidecar
    /// when the format cannot be written.
    static func apply(to url: URL, facts: PhotoFacts, forceSidecar: Bool) throws -> MetadataOutcome {
        let c = changes(for: url, facts: facts)
        if c.isEmpty { return .unchanged }
        if !forceSidecar {
            if let exiftool = exiftoolPath, runExiftool(exiftool, url: url, changes: c) { return .embedded }
            if writeWithImageIO(url: url, changes: c) { return .embedded }
        }
        guard let data = CGImageMetadataCreateXMPData(buildMetadata(c), nil) else { return .unchanged }
        return .sidecar(data as Data)
    }

    /// Builds metadata with the changes applied on top of `base` (or on an empty set, for sidecars).
    static func buildMetadata(_ c: MetadataChanges, base: CGImageMetadata? = nil) -> CGMutableImageMetadata {
        let m = base.flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        func set(_ dict: CFString, _ key: CFString, _ value: Any) {
            _ = CGImageMetadataSetValueMatchingImageProperty(m, dict, key, value as CFTypeRef)
        }
        if let d = c.dateTimeOriginal {
            set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, d)
            if let o = c.offsetTimeOriginal { set(kCGImagePropertyExifDictionary, kCGImagePropertyExifOffsetTimeOriginal, o) }
        }
        if let g = c.gps {
            set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitude, abs(g.lat))
            set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitudeRef, g.lat < 0 ? "S" : "N")
            set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLongitude, abs(g.lon))
            set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLongitudeRef, g.lon < 0 ? "W" : "E")
            if let alt = g.alt {
                set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSAltitude, abs(alt))
                set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSAltitudeRef, alt < 0 ? 1 : 0)
            }
        }
        if let t = c.title { set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCObjectName, t) }
        if let d = c.caption {
            set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCaptionAbstract, d)
            set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFImageDescription, d)
        }
        if let k = c.keywords { set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCKeywords, k) }
        if let r = c.rating { _ = CGImageMetadataSetValueWithPath(m, nil, "xmp:Rating" as CFString, r as CFNumber) }
        return m
    }

    /// Lossless metadata rewrite via ImageIO (the image data itself is not re-encoded).
    static func writeWithImageIO(url: URL, changes c: MetadataChanges) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(src), imageIOEmbeddable.contains(type as String) else { return false }
        let out = url.deletingLastPathComponent()
            .appendingPathComponent(".meta-" + UUID().uuidString + "." + url.pathExtension)
        guard let dst = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil) else { return false }
        // Full existing metadata + changes, without merge: this is the only way ImageIO also
        // rewrites the EXIF block of HEIC files. Image data, HDR gain map and maker notes stay intact.
        let base = CGImageSourceCopyMetadataAtIndex(src, 0, nil)
        let opts: [CFString: Any] = [kCGImageDestinationMetadata: buildMetadata(c, base: base),
                                     kCGImageDestinationMergeMetadata: base == nil]
        var err: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(dst, src, opts as CFDictionary, &err),
              rename(out.path, url.path) == 0 else {
            unlink(out.path)
            return false
        }
        return true
    }

    static func runExiftool(_ path: String, url: URL, changes c: MetadataChanges) -> Bool {
        var a = ["-overwrite_original", "-m", "-q", "-q", "-charset", "iptc=UTF8", "-IPTC:CodedCharacterSet=UTF8"]
        if let d = c.dateTimeOriginal {
            a.append("-EXIF:DateTimeOriginal=\(d)")
            if let o = c.offsetTimeOriginal { a.append("-EXIF:OffsetTimeOriginal=\(o)") }
        }
        if let g = c.gps {
            a += ["-GPSLatitude=\(abs(g.lat))", "-GPSLatitudeRef=\(g.lat < 0 ? "S" : "N")",
                  "-GPSLongitude=\(abs(g.lon))", "-GPSLongitudeRef=\(g.lon < 0 ? "W" : "E")"]
            if let alt = g.alt { a += ["-GPSAltitude=\(abs(alt))", "-GPSAltitudeRef#=\(alt < 0 ? 1 : 0)"] }
        }
        if let t = c.title { a += ["-XMP-dc:Title=\(t)", "-IPTC:ObjectName=\(t)"] }
        if let d = c.caption { a += ["-XMP-dc:Description=\(d)", "-IPTC:Caption-Abstract=\(d)", "-EXIF:ImageDescription=\(d)"] }
        if let ks = c.keywords {
            for k in ks { a += ["-XMP-dc:Subject=\(k)", "-IPTC:Keywords=\(k)"] }
        }
        if let r = c.rating { a.append("-XMP-xmp:Rating=\(r)") }
        a.append(url.path)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = a
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    // MARK: Strip

    enum StripOutcome { case stripped, raw, failed }

    /// Removes all metadata (EXIF, GPS, IPTC, XMP, maker notes) except orientation and the colour
    /// profile, without re-encoding the image. HDR gain maps stay intact. RAW files are not touched.
    static func strip(_ url: URL) -> StripOutcome {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(src) else {
            return .failed
        }
        if let ut = UTType(type as String), ut.conforms(to: .rawImage) { return .raw }
        if imageIOEmbeddable.contains(type as String) {
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
            let m = CGImageMetadataCreateMutable()
            if let o = props[kCGImagePropertyOrientation] {
                _ = CGImageMetadataSetValueMatchingImageProperty(m, kCGImagePropertyTIFFDictionary,
                                                                 kCGImagePropertyTIFFOrientation, o as CFTypeRef)
            }
            let out = url.deletingLastPathComponent()
                .appendingPathComponent(".meta-" + UUID().uuidString + "." + url.pathExtension)
            if let dst = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil) {
                let opts: [CFString: Any] = [kCGImageDestinationMetadata: m,
                                             kCGImageDestinationMergeMetadata: false,
                                             kCGImageMetadataShouldExcludeXMP: true,
                                             kCGImageMetadataShouldExcludeGPS: true]
                if CGImageDestinationCopyImageSource(dst, src, opts as CFDictionary, nil), rename(out.path, url.path) == 0 {
                    return .stripped
                }
            }
            unlink(out.path)
        }
        if let exiftool = exiftoolPath {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exiftool)
            p.arguments = ["-overwrite_original", "-q", "-q", "-all=", "-tagsfromfile", "@",
                           "-Orientation", "-ICC_Profile", url.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                p.waitUntilExit()
                if p.terminationStatus == 0 { return .stripped }
            }
        }
        return .failed
    }

    // MARK: Helpers

    static func parseOffset(_ s: String) -> TimeZone? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let first = t.first, first == "+" || first == "-" else { return nil }
        let parts = t.dropFirst().split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return TimeZone(secondsFromGMT: (first == "-" ? -1 : 1) * (h * 3600 + m * 60))
    }

    static func exifFormatter(_ tz: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        f.timeZone = tz
        return f
    }

    static func offsetString(_ tz: TimeZone, at date: Date) -> String {
        let s = tz.secondsFromGMT(for: date)
        return String(format: "%@%02d:%02d", s < 0 ? "-" : "+", abs(s) / 3600, abs(s) / 60 % 60)
    }
}
