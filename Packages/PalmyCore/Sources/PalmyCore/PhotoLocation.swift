import CoreLocation
import Foundation
import ImageIO

public struct PhotoLocation: Equatable, Sendable {
    public static let fieldPrefix = "photo.location."

    public let latitude: Double
    public let longitude: Double
    public let address: String?

    public var coordinates: String { "\(latitude),\(longitude)" }
    public var displayText: String { address ?? coordinates }

    public func matches(place: String) -> Bool {
        let needle = PhotoLocationQuestion.folded(place)
        return needle.isEmpty || PhotoLocationQuestion.folded(displayText).contains(needle)
    }

    public init?(latitude: Double, longitude: Double, address: String? = nil) {
        guard latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
        self.address = address
    }

    public init?(imageData: Data) {
        guard let image = CGImageSourceCreateWithData(imageData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
              let lon = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        let south = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased() == "S"
        let west = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased() == "W"
        self.init(latitude: south ? -abs(lat) : lat, longitude: west ? -abs(lon) : lon)
    }

    public init?(field: ExtractedField) {
        guard Self.isLocationKey(field.key), field.origin == .user, field.deletedAt == nil else { return nil }
        let lines = field.value.split(separator: "\n", maxSplits: 1)
        let parts = lines.first?.split(separator: ",") ?? []
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { return nil }
        self.init(latitude: lat, longitude: lon, address: lines.count == 2 ? String(lines[1]) : nil)
    }

    public static func isLocationKey(_ key: String) -> Bool { key.hasPrefix(fieldPrefix) }

    var storageValue: String {
        address.map { "\(coordinates)\n\($0)" } ?? coordinates
    }

    public var mapsURL: URL? {
        var url = URLComponents(string: "https://maps.apple.com/")
        url?.queryItems = [
            URLQueryItem(name: "ll", value: coordinates),
            URLQueryItem(name: "q", value: address ?? coordinates),
        ]
        return url?.url
    }

    static func reverseGeocode(_ location: Self) async -> String? {
        let point = CLLocation(latitude: location.latitude, longitude: location.longitude)
        let geocoder = CLGeocoder()
        guard let place = try? await geocoder.reverseGeocodeLocation(point, preferredLocale: .current).first
        else { return nil }
        let street = [place.subThoroughfare, place.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let parts = [street, place.locality, place.administrativeArea, place.country].compactMap { $0 }
        var seen = Set<String>()
        let address = parts.flatMap { $0.components(separatedBy: .newlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: ", ")
        return address.isEmpty ? nil : address
    }
}

public enum PhotoLocationQuestion {
    public static func constraint(in question: String) -> String? {
        let text = folded(question)
        let direct = ["where was ", "where were ", "where did i take ", "location of ", "chup o dau", "chup tai dau"]
        let padded = " " + text + " "
        let photo = ["photo", "photos", "picture", "pictures", "image", "images", "anh", "hinh"]
            .contains { padded.contains(" " + $0 + " ") }
        let capture = padded.contains(" taken ") || padded.contains(" chup ")
        guard photo || capture else { return nil }
        if direct.contains(where: { text.contains($0) }) { return "" }
        let markers = [" taken in ", " taken at ", " chup o ", " chup tai "]
            + (photo ? [" from ", " o ", " tai "] : [])
        for marker in markers {
            if let range = text.range(of: marker), !text[range.upperBound...].isEmpty {
                let place = String(text[range.upperBound...])
                if place.count <= 120, place.contains(where: \.isLetter) { return place }
            }
        }
        return nil
    }

    static func folded(_ value: String) -> String {
        SearchIndex.foldSearchText(value).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}
