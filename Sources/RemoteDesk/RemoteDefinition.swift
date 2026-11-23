import AppKit
import RemoteCore

struct RemoteDefinition {
    static let xiaomiID = "xiaomi-2-pro"

    struct Manifest: Decodable {
        let version: Int
        let id: String
        let localizedName: LocalizedText
        let release: String
        let localizedSummary: LocalizedText?
        let brand: RemoteBrand?
        let devices: [DeviceMatch]
        let front: String
        let capabilities: [Capability]
        let defaults: [String: AgentAction]
        let retiredGestureSlots: [String]
        let behavior: RemoteBehavior
        let target: AppTarget?
        var name: String {
            localizedName.resolve()
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            id = try container.decode(String.self, forKey: .id)
            localizedName = try container.decode(LocalizedText.self, forKey: .name)
            release = try container.decodeIfPresent(String.self, forKey: .release) ?? (version == 1 ? "0.0.0" : "")
            localizedSummary = try container.decodeIfPresent(LocalizedText.self, forKey: .summary)
            brand = try container.decodeIfPresent(RemoteBrand.self, forKey: .brand)
            devices = try container.decode([DeviceMatch].self, forKey: .devices)
            front = try container.decode(String.self, forKey: .front)
            capabilities = try container.decodeIfPresent([Capability].self, forKey: .capabilities) ?? []
            let declaredDefaults = try container.decodeIfPresent([String: AgentAction].self, forKey: .defaults)
            let declaredBehavior = try container.decodeIfPresent(RemoteBehavior.self, forKey: .behavior)
            let declaredTarget = try container.decodeIfPresent(AppTarget.self, forKey: .target)
            defaults = version == 1 ? LegacyRemoteCompatibility
                .defaults(id: id, declared: declaredDefaults) : declaredDefaults ?? [:]
            retiredGestureSlots = try container.decodeIfPresent([String].self, forKey: .retiredGestureSlots) ?? []
            behavior = version == 1 ? LegacyRemoteCompatibility
                .behavior(id: id, declared: declaredBehavior) : declaredBehavior ?? .empty
            target = version == 1 ? LegacyRemoteCompatibility.target(id: id, declared: declaredTarget) : declaredTarget
        }

        fileprivate init() {
            version = 2
            id = ""
            localizedName = LocalizedText("")
            release = "0.0.0"
            localizedSummary = nil
            brand = nil
            devices = []
            front = ""
            capabilities = []
            defaults = [:]
            retiredGestureSlots = []
            behavior = .empty
            target = nil
        }
    }

    struct DeviceMatch: Codable, Hashable {
        let vendor: Int
        let product: Int
        init(vendor: Int, product: Int) {
            self.vendor = vendor
            self.product = product
        }

        init(_ device: DeviceID) {
            self.init(vendor: device.vendor, product: device.product)
        }
    }

    struct Capability: Decodable, Identifiable {
        let id: String
        let localizedName: LocalizedText
        let symbol: String
        let localizedDescription: LocalizedText
        let localizedStatus: LocalizedText?
        let supportedSince: String?
        var name: String {
            localizedName.resolve()
        }

        var description: String {
            localizedDescription.resolve()
        }

        var status: String? {
            localizedStatus?.resolve()
        }

        var statusText: String {
            localizedStatus?.resolve() ?? L10n.tr("硬件具备")
        }
    }

    enum AnnotationSide: String, Decodable {
        case leading, trailing
    }

    struct Layout: Decodable {
        let width: Int
        let height: Int
        let visible: Bounds
        let keys: [RemoteKey]
        let anchors: [Anchor]

        var bodyRatio: CGFloat {
            CGFloat(visible.width) / CGFloat(visible.height)
        }
    }

    struct InputRule: Decodable {
        let key: String
        let collectionPage: Int
        let collectionUsage: Int
        let page: Int
        let usage: Int
        let report: Int?
        let value: Int?
        let acceptsArray: Bool?

        func matches(_ input: InputCode) -> Bool {
            guard collectionPage == input.collectionPage, collectionUsage == input.collectionUsage,
                  page == input.page, report == nil || report == input.report else { return false }
            if acceptsArray == true, input.usage == Int(UInt32.max) {
                return input.value == usage
            }
            return usage == input.usage && (value.map { $0 == input.value } ?? (input.value != 0 || isHat))
        }

        var isHat: Bool {
            page == 1 && usage == 0x39
        }

        func overlaps(_ other: Self) -> Bool {
            guard collectionPage == other.collectionPage, collectionUsage == other.collectionUsage,
                  page == other.page, usage == other.usage,
                  report == nil || other.report == nil || report == other.report else { return false }
            return value == nil || other.value == nil || value == other.value
                || (acceptsArray == true && other.acceptsArray == true)
        }
    }

    let manifest: Manifest
    let layout: Layout
    let inputs: [InputRule]
    let front: URL
    let artwork: NSImage
    var logo: NSImage?

    static var empty: Self {
        Self(
            manifest: Manifest(),
            layout: Layout(
                width: 1,
                height: 1,
                visible: .init(x: 0, y: 0, width: 1, height: 1),
                keys: [],
                anchors: []
            ),
            inputs: [],
            front: URL(fileURLWithPath: "/"),
            artwork: NSImage(size: NSSize(width: 1, height: 1))
        )
    }

    var id: String {
        manifest.id
    }

    var actionSlots: Set<String> {
        Set(layout.keys.flatMap(\.actionSlots))
    }

    func accepts(actions: [String: AgentAction]) -> Bool {
        actions.keys.allSatisfy(actionSlots.contains)
            && !actions.values.contains(where: \.isRemovedVoiceBinding)
            && !actions.values.contains(where: {
                if case let .codexConversation(command) = $0 {
                    return !command.scrollsReply
                }
                return false
            })
            && layout.keys.allSatisfy { key in
                if case .heldShortcut = actions[key.id] {
                    return false
                }
                if case .heldShortcut = actions[key.doubleSlot] {
                    return false
                }
                if case let .heldShortcut(shortcut) = actions[key.holdSlot],
                   shortcut.platform != "macOS" {
                    return false
                }
                let variants = [actions[key.doubleSlot], actions[key.holdSlot]].compactMap(\.self)
                guard !variants.contains(where: \.isVoiceTrigger) else { return false }
                guard let primary = actions[key.id], primary.isVoiceTrigger else { return true }
                if case let .voiceShortcut(_, shortcut) = primary, !shortcut.isVoiceCombination {
                    return false
                }
                return variants.isEmpty
            }
    }

    func slot(for input: InputCode) -> String? {
        inputs.first { $0.matches(input) }?.key
    }

    func coalescedSlot(for input: InputCode) -> String? {
        guard let rule = inputs.first(where: { $0.matches(input) }) else { return nil }
        if manifest.behavior.coalescedKeys.contains(rule.key) {
            return rule.key
        }
        // macOS can expose a keyboard array and its per-key element for the
        // same physical press. A duplicate voice action can toggle dictation twice.
        guard rule.acceptsArray == true, let usage = input.keyboardUsage,
              (0x4F ... 0x52).contains(usage) || rule.key == "voice" else { return nil }
        return rule.key
    }
}

extension RemoteDefinition.Manifest {
    private enum CodingKeys: String, CodingKey {
        case version, id, name, release, summary, brand, devices, front, capabilities, defaults,
             retiredGestureSlots,
             behavior, target
    }
}

extension RemoteDefinition.Capability {
    private enum CodingKeys: String, CodingKey {
        case id, localizedName = "name", symbol, localizedDescription = "description", localizedStatus = "status"
        case supportedSince
    }
}

extension RemoteDefinition.Layout {
    struct Bounds: Decodable {
        let originX: Int
        let originY: Int
        let width: Int
        let height: Int

        init(x originX: Int, y originY: Int, width: Int, height: Int) {
            self.originX = originX
            self.originY = originY
            self.width = width
            self.height = height
        }

        var rect: CGRect {
            CGRect(x: originX, y: originY, width: width, height: height)
        }
    }

    struct Anchor: Decodable {
        let capability: String
        let shape: Hotspot
        let annotationSide: RemoteDefinition.AnnotationSide?
    }
}

extension RemoteDefinition.Layout.Bounds {
    private enum CodingKeys: String, CodingKey {
        case originX = "x", originY = "y", width, height
    }
}

struct RemoteKey: Decodable, Identifiable {
    let id: String
    let localizedName: LocalizedText
    var name: String {
        localizedName.resolve()
    }

    let symbol: String
    let shape: Hotspot
    let longPress: Bool?
    let doublePress: Bool?
    let annotationSide: RemoteDefinition.AnnotationSide?

    private enum CodingKeys: String, CodingKey {
        case id, localizedName = "name", symbol, shape, longPress, doublePress, annotationSide
    }

    init(
        id: String,
        name: String,
        symbol: String,
        shape: Hotspot,
        longPress: Bool?,
        doublePress: Bool?,
        annotationSide: RemoteDefinition.AnnotationSide?
    ) {
        self.id = id
        localizedName = LocalizedText(name)
        self.symbol = symbol
        self.shape = shape
        self.longPress = longPress
        self.doublePress = doublePress
        self.annotationSide = annotationSide
    }

    var holdSlot: String {
        id + "-long"
    }

    var doubleSlot: String {
        id + "-double"
    }

    var actionSlots: [String] {
        [id] + (doublePress == true ? [doubleSlot] : []) + (longPress == true ? [holdSlot] : [])
    }
}

struct Hotspot: Decodable {
    enum Kind: String, Decodable { case ellipse, rectangle, sector }
    let kind: Kind
    let centerX: Double
    let centerY: Double
    let width: Double
    let height: Double
    let angle: Double?
    let innerRatio: Double?

    private enum CodingKeys: String, CodingKey {
        case kind, centerX = "x", centerY = "y", width, height, angle, innerRatio
    }

    func isInside(_ layout: RemoteDefinition.Layout) -> Bool {
        guard width > 0, height > 0,
              layout.visible.rect.contains(CGRect(
                  x: (centerX - width / 2) * Double(layout.width),
                  y: (centerY - height / 2) * Double(layout.height),
                  width: width * Double(layout.width),
                  height: height * Double(layout.height)
              )) else { return false }
        if kind == .sector {
            return (-360 ... 360).contains(angle ?? .infinity) && (0 ..< 1).contains(innerRatio ?? -1)
        }
        return true
    }
}
