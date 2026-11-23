import ApplicationServices
import Foundation

enum Accessibility {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func canPress(_ element: AXUIElement) -> Bool {
        var actions: CFArray?
        guard AXUIElementCopyActionNames(element, &actions) == .success,
              let names = actions as? [String], names.contains(kAXPressAction),
              value(element, kAXEnabledAttribute) as? Bool == true else { return false }
        return true
    }

    static func press(_ element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        func read(_ attribute: String, type: AXValueType, into output: inout some Any) -> Bool {
            guard let raw = value(element, attribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
            let geometry = unsafeDowncast(raw, to: AXValue.self)
            return withUnsafeMutablePointer(to: &output) { AXValueGetValue(geometry, type, $0) }
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard read(kAXPositionAttribute, type: .cgPoint, into: &point),
              read(kAXSizeAttribute, type: .cgSize, into: &size), size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }
}
