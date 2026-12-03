import AppKit
@testable import RemoteDesk
import Testing

@Test
func onlyFocusChangesFromUserInputEventsCountAsUserIntent() {
    #expect(Workspace.focusWasAssignedAutomatically(currentEventType: nil))
    #expect(Workspace.focusWasAssignedAutomatically(currentEventType: .appKitDefined))
    #expect(Workspace.focusWasAssignedAutomatically(currentEventType: .systemDefined))
    #expect(Workspace.focusWasAssignedAutomatically(currentEventType: .applicationDefined))
    #expect(Workspace.focusWasAssignedAutomatically(currentEventType: .periodic))
}

@Test
func keyboardAndPointerEventsKeepTheirFocus() {
    let userInputEvents: [NSEvent.EventType] = [
        .keyDown, .keyUp, .flagsChanged,
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp, .scrollWheel
    ]
    for event in userInputEvents {
        #expect(!Workspace.focusWasAssignedAutomatically(currentEventType: event), "\(event) keeps focus")
    }
}

@Test
func sidebarFocusBorderFollowsNavigationEvenIfTheFocusedItemDoesNotChange() {
    for key: UInt16 in [48, 123, 124, 125, 126] {
        #expect(SidebarNavigationObserver.keyboardIntent(type: .keyDown, keyCode: key) == true)
    }
    for type: NSEvent.EventType in [.leftMouseDown, .rightMouseDown, .otherMouseDown] {
        #expect(SidebarNavigationObserver.keyboardIntent(type: type) == false)
    }
    #expect(SidebarNavigationObserver.keyboardIntent(type: .keyDown, keyCode: 1) == nil)
    #expect(SidebarNavigationObserver.keyboardIntent(type: .appKitDefined) == nil)
}
