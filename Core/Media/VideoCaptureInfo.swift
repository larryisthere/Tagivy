import AVFoundation
import Foundation

/// Where and with what a video was shot, read from the file's metadata, or for cameras that keep it
/// beside the clip, from the clip's XML file. Read when the video is shown and never written anywhere.
struct VideoCaptureInfo: Equatable, Sendable {
    var cameraMake: String?
    var cameraModel: String?
    var coordinate: CaptureCoordinate?

    var isEmpty: Bool { camera == nil && coordinate == nil }

    /// The camera as one name: the model alone when it already names the maker, as "iPhone 15 Pro" does
    /// not but "Canon EOS R5" does.
    var camera: String? {
        let make = cameraMake.map(Self.displayMake)
        switch (make, cameraModel) {
        case let (make?, model?):
            // Makers such as NIKON CORPORATION name themselves again in the model: NIKON Z 6.
            let makerName = make.split(separator: " ").first.map(String.init) ?? make
            if model.range(of: makerName, options: [.caseInsensitive, .anchored]) != nil { return model }
            return "\(make) \(model)"
        case let (make?, nil): return make
        case let (nil, model?): return model
        case (nil, nil): return nil
        }
    }

    /// Makers some cameras write in capitals, such as CANON, read as a name: Canon. Short ones such as
    /// DJI or JVC stay as they are.
    /// Short words such as OM or HMD stay in capitals, as they are usually initials.
    private static func displayMake(_ make: String) -> String {
        // Company suffixes say nothing about the camera: NIKON CORPORATION is Nikon.
        let suffixes: Set<String> = ["CORPORATION", "CORP", "CORP.", "CO.", "CO.,", "LTD", "LTD.", "INC", "INC.", "CO.,LTD."]
        var words = make.split(separator: " ").map(String.init)
        while words.count > 1, let last = words.last, suffixes.contains(last.uppercased()) { words.removeLast() }
        let name = words.joined(separator: " ")
        guard name.rangeOfCharacter(from: .lowercaseLetters) == nil else { return name }
        return words.map { $0.count > 3 ? $0.capitalized : $0 }.joined(separator: " ")
    }
}

struct CaptureCoordinate: Equatable, Sendable {
    let latitude: Double
    let longitude: Double

    /// Such as 35.6586° N, 139.7454° E.
    var displayString: String {
        // Always a decimal point: a decimal comma would read as the separator between the two numbers.
        let format = FloatingPointFormatStyle<Double>.number
            .precision(.fractionLength(4))
            .locale(Locale(identifier: "en_US_POSIX"))
        let latitudeText = abs(latitude).formatted(format) + "° " + (latitude < 0 ? "S" : "N")
        let longitudeText = abs(longitude).formatted(format) + "° " + (longitude < 0 ? "W" : "E")
        return "\(latitudeText), \(longitudeText)"
    }

    /// Reads an ISO 6709 point such as `+35.6586+139.7454+012.000/`, the form phones and cameras write
    /// into QuickTime and MP4 files. Degrees may also be written with minutes, or minutes and seconds.
    /// A point at exactly 0, 0 is what cameras write without a GPS fix, so it reads as no location.
    init?(iso6709 text: String) {
        let scalars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var index = 0
        func component(integerDigits degreeDigits: Int) -> Double? {
            guard index < scalars.count, scalars[index] == "+" || scalars[index] == "-" else { return nil }
            let sign: Double = scalars[index] == "-" ? -1 : 1
            index += 1
            let start = index
            while index < scalars.count, scalars[index].isNumber || scalars[index] == "." { index += 1 }
            let number = String(scalars[start..<index])
            let integerPart = number.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            guard let value = Double(number), !integerPart.isEmpty else { return nil }
            let integerValue = Double(integerPart) ?? 0
            let fraction = value - integerValue
            switch integerPart.count {
            case 1...degreeDigits:
                // Degrees, written with or without leading zeros: +48.8584+2.2945/.
                return sign * value
            case degreeDigits + 2:
                let degrees = (integerValue / 100).rounded(.down)
                let minutes = integerValue - degrees * 100 + fraction
                guard minutes < 60 else { return nil }
                return sign * (degrees + minutes / 60)
            case degreeDigits + 4:
                let degrees = (integerValue / 10_000).rounded(.down)
                let minutes = ((integerValue - degrees * 10_000) / 100).rounded(.down)
                let seconds = integerValue - degrees * 10_000 - minutes * 100 + fraction
                guard minutes < 60, seconds < 60 else { return nil }
                return sign * (degrees + minutes / 60 + seconds / 3600)
            default:
                return nil
            }
        }
        guard let latitude = component(integerDigits: 2),
              let longitude = component(integerDigits: 3),
              (-90...90).contains(latitude),
              (-180...180).contains(longitude),
              latitude != 0 || longitude != 0 else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

extension VideoCaptureInfo {
    /// Reads the file's metadata, then the clip XML beside it for what the file lacks. Nil when the
    /// file's metadata couldn't be read and the XML gave nothing either, so a later look tries again.
    static func load(fileURL: URL) async -> VideoCaptureInfo? {
        var info = VideoCaptureInfo()
        let asset = AVURLAsset(url: fileURL)
        let metadata = try? await asset.load(.metadata)
        // Make, model and location may only be reachable through the common key space.
        let commonMetadata = (try? await asset.load(.commonMetadata)) ?? []
        if let metadata {
            let items = metadata + commonMetadata
            info.cameraMake = await firstString(in: items, for: [
                .quickTimeMetadataMake, .quickTimeUserDataMake, .commonIdentifierMake,
            ])
            info.cameraModel = await firstString(in: items, for: [
                .quickTimeMetadataModel, .quickTimeUserDataModel, .commonIdentifierModel,
            ])
            for location in await strings(in: items, for: [
                .quickTimeMetadataLocationISO6709, .quickTimeUserDataLocationISO6709, .commonIdentifierLocation,
            ]) {
                if let coordinate = CaptureCoordinate(iso6709: location) {
                    info.coordinate = coordinate
                    break
                }
            }
        }
        if info.camera == nil, let device = clipXMLDevice(besides: fileURL) {
            info.cameraMake = device.make
            info.cameraModel = device.model
        }
        if metadata == nil, info.isEmpty { return nil }
        return info
    }

    private static func firstString(in items: [AVMetadataItem], for identifiers: [AVMetadataIdentifier]) async -> String? {
        await strings(in: items, for: identifiers).first
    }

    /// The non-empty string values of the items, in the order of the identifiers.
    private static func strings(in items: [AVMetadataItem], for identifiers: [AVMetadataIdentifier]) async -> [String] {
        var values: [String] = []
        for identifier in identifiers {
            for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
                if let value = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty {
                    values.append(value)
                }
            }
        }
        return values
    }

    /// Canon XF cameras keep the camera in a clip folder's XML: `AA0211/AA0211.XML` beside
    /// `AA0211/AA021101.MXF`. Read only when the folder is one Tagivy can already read.
    private static func clipXMLDevice(besides fileURL: URL) -> (make: String?, model: String?)? {
        let folder = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        var stems = [stem]
        if stem.count > 2, stem.suffix(2).allSatisfy(\.isNumber) { stems.append(String(stem.dropLast(2))) }
        for candidate in stems {
            for pathExtension in ["XML", "xml"] {
                let url = folder.appendingPathComponent(candidate).appendingPathExtension(pathExtension)
                // A clip XML still in iCloud would download just to show Details; skip it.
                guard !VideoCloudReadiness.isPlaceholder(at: url),
                      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size < 1_000_000,
                      let data = try? Data(contentsOf: url),
                      let device = canonClipDevice(xml: data) else { continue }
                return device
            }
        }
        return nil
    }

    /// The `Device` of a Canon `VideoClip` XML: its `Manufacturer` and `ModelName`.
    static func canonClipDevice(xml data: Data) -> (make: String?, model: String?)? {
        guard let document = try? XMLDocument(data: data),
              document.rootElement()?.localName == "VideoClip" else { return nil }
        func value(_ name: String) -> String? {
            let nodes = try? document.nodes(forXPath: "/*[local-name()='VideoClip']/*[local-name()='Device']/*[local-name()='\(name)']")
            let text = nodes?.first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            return text?.isEmpty == false ? text : nil
        }
        let make = value("Manufacturer")
        let model = value("ModelName")
        guard make != nil || model != nil else { return nil }
        return (make, model)
    }
}
