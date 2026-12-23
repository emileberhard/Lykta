import Foundation
#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif

public struct LyktaActivity: Codable, Hashable, Sendable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    public struct ContentState: Codable, Hashable, Sendable {
        public static let compactSince = Version(0, 8, 0)

        private enum Form: Hashable, Sendable {
            case legacy, compact
        }

        public let title: String
        public let layout: Layout?
        private let packed: Data
        private let form: Form
        private let hash: UInt64

        public init(title: String, layout json: [UInt8]) throws(LayoutError) {
            self.title = title
            layout = try Layout(json: json)
            packed = Data(try Deflate.compress(json))
            form = .legacy
            hash = fnv1a(Array(title.utf8) + [0] + Array(packed))
        }

        private init(title: String, layout: Layout?, packed: Data, form: Form, hash: UInt64) {
            self.title = title
            self.layout = layout
            self.packed = packed
            self.form = form
            self.hash = hash
        }

        public var fingerprint: String {
            String(hash, radix: 16)
        }

        public static func isCompact(for layoutVersion: Version?) -> Bool {
            layoutVersion.map { $0 >= compactSince } ?? false
        }

        public static func compressedByteCount(of layout: [UInt8], for layoutVersion: Version?) throws(LayoutError) -> Int {
            try Deflate.compress(layout, dictionary: isCompact(for: layoutVersion) ? WireDictionary.v1 : []).count
        }

        public func encoded(for layoutVersion: Version?) throws(LayoutError) -> Self {
            guard form == .legacy, Self.isCompact(for: layoutVersion) else { return self }
            return Self(title: title, layout: layout, packed: Data(try Deflate.compress(unpacked(), dictionary: WireDictionary.v1)), form: .compact, hash: hash)
        }

        private func unpacked() throws(LayoutError) -> [UInt8] {
            guard let json = Deflate.decompress(Array(packed), limit: Layout.maximumBytes, dictionary: form == .compact ? WireDictionary.v1 : []) else {
                throw LayoutError("the stored layout cannot be decompressed")
            }
            return json
        }

        public func encoded(showing count: Int, of presses: Presses) throws(LayoutError) -> Self? {
            let json = presses.layout(showing: count).json
            guard json.count <= Layout.maximumBytes else { return nil }
            return Self(title: title, layout: layout, packed: Data(try Deflate.compress(json, dictionary: WireDictionary.v1)), form: .compact, hash: hash)
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            title = try fields.decode(String.self, forKey: .title)
            if let text = try? fields.decode(String.self, forKey: .layout), text.hasPrefix(CompactFrame.prefix) {
                guard let frame = CompactFrame(text) else {
                    throw DecodingError.dataCorruptedError(forKey: .layout, in: fields, debugDescription: "invalid compact layout")
                }
                packed = Data(frame.packed)
                form = .compact
                hash = frame.hash
            } else {
                packed = try fields.decode(Data.self, forKey: .layout)
                form = .legacy
                hash = fnv1a(Array(title.utf8) + [0] + Array(packed))
            }
            layout = switch form {
            case .legacy: Deflate.decompress(Array(packed), limit: Layout.maximumBytes).flatMap { try? Layout(json: $0) }
            case .compact: Deflate.decompress(Array(packed), limit: Layout.maximumBytes, dictionary: WireDictionary.v1).flatMap { try? Layout(delivered: $0) }
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(title, forKey: .title)
            switch form {
            case .legacy:
                try fields.encode(packed, forKey: .layout)
            case .compact:
                try fields.encode(CompactFrame(hash: hash, packed: Array(packed)).text, forKey: .layout)
            }
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.title == rhs.title && lhs.packed == rhs.packed && lhs.form == rhs.form && lhs.hash == rhs.hash
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(title)
            hasher.combine(packed)
            hasher.combine(form)
            hasher.combine(hash)
        }

        private enum CodingKeys: String, CodingKey {
            case title, layout
        }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
extension LyktaActivity: ActivityAttributes {}
#endif
