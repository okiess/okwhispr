import Foundation
import ApplicationServices
import AppKit

/// Direct text insertion via macOS Accessibility API.
///
/// Inserts text at the cursor of the currently focused AXTextField /
/// AXTextArea (replacing only the current selection) without touching the
/// pasteboard. Requires Accessibility permission.
/// Returns true on success, false if the element is not suitable or the set
/// operation fails.
enum AccessibilityTextInjector {

    static func inject(_ text: String) -> Bool {
        guard Permissions.accessibilityGranted else {
            AppLogger.log("AccessibilityTextInjector: permission not granted")
            return false
        }

        guard let app = NSWorkspace.shared.frontmostApplication else {
            AppLogger.log("AccessibilityTextInjector: no frontmost app")
            return false
        }

        let pid = app.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)

        var focusedElement: AnyObject?
        let focusedResult = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)
        guard focusedResult == .success, let raw = focusedElement else {
            AppLogger.log("AccessibilityTextInjector: could not get focused element, result=\(focusedResult.rawValue)")
            return false
        }
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            AppLogger.log("AccessibilityTextInjector: focused element is not an AXUIElement")
            return false
        }
        let element = raw as! AXUIElement

        // Determine role
        var roleValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue) == .success,
              let role = roleValue as? String else {
            AppLogger.log("AccessibilityTextInjector: could not get role")
            return false
        }

        let allowedRoles: Set<String> = ["AXTextField", "AXTextArea"]
        guard allowedRoles.contains(role) else {
            AppLogger.log("AccessibilityTextInjector: role \(role) not injectable")
            return false
        }

        // Secure text fields are left to the pasteboard fallback: they do not
        // expose their value, so the insertion cannot be verified. They report
        // role AXTextField, so the subrole has to be checked.
        var subroleValue: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleValue) == .success,
           let subrole = subroleValue as? String,
           subrole == (kAXSecureTextFieldSubrole as String) {
            AppLogger.log("AccessibilityTextInjector: secure text field, using fallback")
            return false
        }

        // Insert at the cursor by replacing the current selection. Setting
        // kAXValueAttribute would replace the whole content of the field.
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else {
            AppLogger.log("AccessibilityTextInjector: role=\(role) selected text not settable")
            return false
        }

        // Only use AX insertion when the result can be verified. Without a
        // readable value, an app that falsely reports success would silently
        // drop the transcript.
        guard let before = currentValue(of: element) else {
            AppLogger.log("AccessibilityTextInjector: role=\(role) value not readable, using fallback")
            return false
        }

        let setResult = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFTypeRef)
        guard setResult == .success else {
            AppLogger.log("AccessibilityTextInjector: role=\(role) setResult=\(setResult.rawValue)")
            return false
        }

        // Some apps report success without changing anything, others (web
        // views, Electron) apply the change asynchronously. Poll briefly so a
        // late update is not mistaken for a failure, which would paste twice.
        if waitForValueChange(of: element, from: before) {
            AppLogger.log("AccessibilityTextInjector: role=\(role) inserted at cursor")
            return true
        }

        AppLogger.log("AccessibilityTextInjector: role=\(role) reported success but value unchanged")
        return false
    }

    private static func waitForValueChange(of element: AXUIElement, from before: String) -> Bool {
        let pollInterval: TimeInterval = 0.02
        let maxAttempts = 5
        for attempt in 0...maxAttempts {
            if let after = currentValue(of: element), after != before {
                return true
            }
            if attempt < maxAttempts {
                Thread.sleep(forTimeInterval: pollInterval)
            }
        }
        return false
    }

    private static func currentValue(of element: AXUIElement) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }
}
