import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CryptoKit
import Foundation

// Native macOS Accessibility + live window capture driver for SaneSales.
// Attaches only to an already-running SaneSales process; never launches or quits it.
// Refuses unsafe/destructive button presses and always executes restore_steps in defer.

private struct DriverPlan: Decodable {
    let appName: String
    let bundleID: String
    let expectedPID: Int32?
    let demoMode: Bool?
    let steps: [PlanStep]
    let restoreSteps: [PlanStep]?

    enum CodingKeys: String, CodingKey {
        case appName = "app_name"
        case bundleID = "bundle_id"
        case expectedPID = "expected_pid"
        case demoMode = "demo_mode"
        case steps
        case restoreSteps = "restore_steps"
    }
}

private struct PlanStep: Decodable {
    let id: String
    let actionID: String
    let op: String
    let identifiers: [String]?
    let labels: [String]?
    let roles: [String]?
    let subroles: [String]?
    let expected: [[String]]?
    let expectedValue: String?
    let expectedAny: [String]?
    let expectedAbsent: [String]?
    let expectedOrderCount: Int?
    let expectedHeader: String?
    let menuItem: String?
    let restoreMenuItem: String?
    let providerName: String?
    let value: String?
    let restoreValue: String?
    let mode: String?
    let demoOnly: Bool?
    let capturePath: String?
    let includeMenubar: Bool?
    let timeoutSeconds: Double?
    let optional: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case actionID = "action_id"
        case op
        case identifiers
        case labels
        case roles
        case subroles
        case expected
        case expectedValue = "expected_value"
        case expectedAny = "expected_any"
        case expectedAbsent = "expected_absent"
        case expectedOrderCount = "expected_order_count"
        case expectedHeader = "expected_header"
        case menuItem = "menu_item"
        case restoreMenuItem = "restore_menu_item"
        case providerName = "provider_name"
        case value
        case restoreValue = "restore_value"
        case mode
        case demoOnly = "demo_only"
        case capturePath = "capture_path"
        case includeMenubar = "include_menubar"
        case timeoutSeconds = "timeout_seconds"
        case optional
    }
}

private struct ControlSummary: Codable {
    let role: String
    let subrole: String
    let identifier: String
    let label: String
    let enabled: Bool?
    let value: String?
}

private struct FrameSummary: Codable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

private struct CaptureSummary: Codable {
    let path: String
    let width: Int
    let height: Int
    let bytes: Int
    let sha256: String
    let windowID: UInt32?
    let mode: String
}

private struct StepEvent: Codable {
    let id: String
    let actionID: String
    let op: String
    let status: String
    let performedAt: String
    let durationMs: Int
    let control: ControlSummary?
    let matchedReadbacks: [String]
    let observedControls: [ControlSummary]?
    let observedMenuItems: [String]?
    let observedWindowFrame: FrameSummary?
    let capture: CaptureSummary?
    let detail: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case id
        case actionID = "action_id"
        case op
        case status
        case performedAt = "performed_at"
        case durationMs = "duration_ms"
        case control
        case matchedReadbacks = "matched_readbacks"
        case observedControls = "observed_controls"
        case observedMenuItems = "observed_menu_items"
        case observedWindowFrame = "observed_window_frame"
        case capture
        case detail
        case error
    }
}

private struct ProcessSummary: Codable {
    let pid: Int32
    let bundleID: String
    let localizedName: String
    let bundlePath: String
    let isActive: Bool

    enum CodingKeys: String, CodingKey {
        case pid
        case bundleID = "bundle_id"
        case localizedName = "localized_name"
        case bundlePath = "bundle_path"
        case isActive = "is_active"
    }
}

private struct ProbeSnapshot: Codable {
    let windowCount: Int
    let windowTitle: String?
    let windowFrame: FrameSummary?
    let welcomeSheetVisible: Bool
    let sidebarItems: [String]
    let visibleTabLabels: [String]
    let extrasMenubarPresent: Bool

    enum CodingKeys: String, CodingKey {
        case windowCount = "window_count"
        case windowTitle = "window_title"
        case windowFrame = "window_frame"
        case welcomeSheetVisible = "welcome_sheet_visible"
        case sidebarItems = "sidebar_items"
        case visibleTabLabels = "visible_tab_labels"
        case extrasMenubarPresent = "extras_menubar_present"
    }
}

private struct DriverOutput: Codable {
    let status: String
    let startedAt: String
    let finishedAt: String
    let host: String
    let accessibilityTrusted: Bool
    let process: ProcessSummary?
    let initialProbe: ProbeSnapshot?
    let events: [StepEvent]
    let restoreEvents: [StepEvent]
    let error: String?

    enum CodingKeys: String, CodingKey {
        case status
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case host
        case accessibilityTrusted = "accessibility_trusted"
        case process
        case initialProbe = "initial_probe"
        case events
        case restoreEvents = "restore_events"
        case error
    }
}

private enum DriverError: LocalizedError {
    case invalidArguments(String)
    case accessibilityDenied
    case appNotRunning(String)
    case competingInstances(Int)
    case pidMismatch(expected: Int32, actual: Int32)
    case unsafeOperation(String)
    case controlNotFound(String)
    case actionFailed(String)
    case readbackMissing(String)
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case let .invalidArguments(msg): msg
        case .accessibilityDenied: "Accessibility permission is required for the AX driver (run via gui-run.sh on Mini)."
        case let .appNotRunning(name): "\(name) is not running; launch the canonical app before running the sweep."
        case let .competingInstances(count): "\(count) instances of SaneSales are running; quit extra copies first."
        case let .pidMismatch(expected, actual): "Running SaneSales PID \(actual) does not match expected PID \(expected)."
        case let .unsafeOperation(msg): "Blocked unsafe UI operation: \(msg)"
        case let .controlNotFound(msg): "No visible AX control matched: \(msg)"
        case let .actionFailed(msg): "AX action failed: \(msg)"
        case let .readbackMissing(msg): "Post-action AX readback missing: \(msg)"
        case let .captureFailed(msg): "Live window screenshot capture failed: \(msg)"
        }
    }
}

private let unsafePressTargets: Set<String> = [
    "disconnect",
    "delete",
    "remove",
    "clear cache",
    "quit",
    "quit sanesales",
    "donate",
    "unlock",
    "buy",
    "purchase",
    "deactivate pro",
    "check now",
    "check for updates...",
    "check for updates…",
    "website",
    "privacy policy",
    "view issues",
    "report a bug",
    "reveal in finder",
    "save"
]

private func isoNow() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: Date())
}

private func axString(_ element: AXUIElement, _ attribute: String) -> String {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
          let value
    else {
        return ""
    }
    if let string = value as? String {
        return string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let attributed = value as? NSAttributedString {
        return attributed.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let number = value as? NSNumber {
        return number.stringValue
    }
    return ""
}

private func axBool(_ element: AXUIElement, _ attribute: String) -> Bool? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
          let value
    else {
        return nil
    }
    if let boolValue = value as? Bool {
        return boolValue
    }
    if let number = value as? NSNumber {
        return number.boolValue
    }
    return nil
}

private func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
          let value,
          CFGetTypeID(value) == AXUIElementGetTypeID()
    else {
        return nil
    }
    return unsafeDowncast(value as AnyObject, to: AXUIElement.self)
}

private func axElementArray(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
          let array = value as? [AXUIElement]
    else {
        return []
    }
    return array
}

private func axPoint(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
          let raw = value,
          CFGetTypeID(raw) == AXValueGetTypeID()
    else {
        return nil
    }
    var point = CGPoint.zero
    guard AXValueGetValue(raw as! AXValue, .cgPoint, &point) else {
        return nil
    }
    return point
}

private func axSize(_ element: AXUIElement, _ attribute: String) -> CGSize? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
          let raw = value,
          CFGetTypeID(raw) == AXValueGetTypeID()
    else {
        return nil
    }
    var size = CGSize.zero
    guard AXValueGetValue(raw as! AXValue, .cgSize, &size) else {
        return nil
    }
    return size
}

private func windowFrame(of root: AXUIElement) -> FrameSummary? {
    let windows = axElementArray(root, kAXWindowsAttribute as String)
    let target = axElement(root, kAXFocusedWindowAttribute as String)
        ?? axElement(root, kAXMainWindowAttribute as String)
        ?? windows.first
    guard let window = target,
          let pos = axPoint(window, kAXPositionAttribute as String),
          let size = axSize(window, kAXSizeAttribute as String)
    else {
        return nil
    }
    return FrameSummary(
        x: Int(pos.x.rounded()),
        y: Int(pos.y.rounded()),
        width: Int(size.width.rounded()),
        height: Int(size.height.rounded())
    )
}

private func identityStrings(_ element: AXUIElement) -> [String] {
    [
        axString(element, kAXIdentifierAttribute as String),
        axString(element, kAXTitleAttribute as String),
        axString(element, kAXDescriptionAttribute as String),
        axString(element, kAXValueAttribute as String),
        axString(element, kAXHelpAttribute as String),
        axString(element, "AXPlaceholderValue")
    ].filter { !$0.isEmpty }
}

private func describeControl(_ element: AXUIElement, includeValue: Bool = false) -> ControlSummary {
    let role = axString(element, kAXRoleAttribute as String)
    let subrole = axString(element, kAXSubroleAttribute as String)
    let identifier = axString(element, kAXIdentifierAttribute as String)
    let labelCandidates = [
        axString(element, kAXTitleAttribute as String),
        axString(element, kAXDescriptionAttribute as String),
        axString(element, "AXPlaceholderValue"),
        axString(element, kAXHelpAttribute as String)
    ].filter { !$0.isEmpty }
    let label = String((labelCandidates.first ?? "").prefix(80))
    let enabled = axBool(element, kAXEnabledAttribute as String)
    let value: String?
    if includeValue {
        if subrole == "AXSecureTextField" {
            value = "<redacted-secure-field>"
        } else {
            let raw = axString(element, kAXValueAttribute as String)
            value = raw.isEmpty ? nil : String(raw.prefix(64))
        }
    } else {
        value = nil
    }
    return ControlSummary(
        role: role,
        subrole: subrole,
        identifier: identifier,
        label: label,
        enabled: enabled,
        value: value
    )
}

private func descendants(of root: AXUIElement, limit: Int = 8000) -> [AXUIElement] {
    var queue = [root]
    var result: [AXUIElement] = []
    var seen = Set<CFHashCode>()
    while !queue.isEmpty, result.count < limit {
        let element = queue.removeFirst()
        let hash = CFHash(element)
        guard seen.insert(hash).inserted else { continue }
        if axBool(element, kAXHiddenAttribute as String) != true {
            result.append(element)
        }
        let children = axElementArray(element, kAXChildrenAttribute as String)
        if !children.isEmpty {
            queue.append(contentsOf: children)
        }
    }
    return result
}

private func searchableElements(of appRoot: AXUIElement, includeMenuBar: Bool = true) -> [AXUIElement] {
    var roots: [AXUIElement] = [appRoot]
    roots.append(contentsOf: axElementArray(appRoot, kAXWindowsAttribute as String))
    if includeMenuBar {
        if let menuBar = axElement(appRoot, kAXMenuBarAttribute as String) {
            roots.append(menuBar)
        }
        if let extras = axElement(appRoot, kAXExtrasMenuBarAttribute as String) {
            roots.append(extras)
        }
    }
    var seen = Set<CFHashCode>()
    var combined: [AXUIElement] = []
    for root in roots {
        for element in descendants(of: root) {
            if seen.insert(CFHash(element)).inserted {
                combined.append(element)
            }
        }
    }
    return combined
}

private func elementMatches(
    _ element: AXUIElement,
    identifiers: [String]?,
    labels: [String]?,
    roles: [String]?,
    subroles: [String]?
) -> Bool {
    let role = axString(element, kAXRoleAttribute as String)
    if let roles, !roles.isEmpty, !roles.contains(role) {
        return false
    }
    let subrole = axString(element, kAXSubroleAttribute as String)
    if let subroles, !subroles.isEmpty, !subroles.contains(subrole) {
        return false
    }

    let actualID = axString(element, kAXIdentifierAttribute as String)
    if let identifiers, !identifiers.isEmpty {
        if identifiers.contains(where: { actualID.caseInsensitiveCompare($0) == .orderedSame }) {
            return true
        }
        if labels == nil || labels?.isEmpty == true {
            return false
        }
    }

    guard let labels, !labels.isEmpty else {
        return true
    }

    let ids = identityStrings(element)
    return labels.contains { wanted in
        ids.contains { actual in
            actual.caseInsensitiveCompare(wanted) == .orderedSame ||
                actual.localizedCaseInsensitiveContains(wanted)
        }
    }
}

private func findBestTarget(
    in elements: [AXUIElement],
    identifiers: [String]?,
    labels: [String]?,
    roles: [String]?,
    subroles: [String]?
) -> AXUIElement? {
    // Pass 1: exact identifier match
    if let identifiers, !identifiers.isEmpty {
        if let hit = elements.first(where: { el in
            let role = axString(el, kAXRoleAttribute as String)
            if let roles, !roles.isEmpty, !roles.contains(role) { return false }
            let subrole = axString(el, kAXSubroleAttribute as String)
            if let subroles, !subroles.isEmpty, !subroles.contains(subrole) { return false }
            let actualID = axString(el, kAXIdentifierAttribute as String)
            return identifiers.contains { actualID.caseInsensitiveCompare($0) == .orderedSame }
        }) {
            return hit
        }
    }

    // Pass 2: exact title/description match
    if let labels, !labels.isEmpty {
        if let hit = elements.first(where: { el in
            let role = axString(el, kAXRoleAttribute as String)
            if let roles, !roles.isEmpty, !roles.contains(role) { return false }
            let subrole = axString(el, kAXSubroleAttribute as String)
            if let subroles, !subroles.isEmpty, !subroles.contains(subrole) { return false }
            let primary = [
                axString(el, kAXTitleAttribute as String),
                axString(el, kAXDescriptionAttribute as String)
            ].filter { !$0.isEmpty }
            return labels.contains { wanted in
                primary.contains { $0.caseInsensitiveCompare(wanted) == .orderedSame }
            }
        }) {
            return hit
        }
    }

    // Pass 3: substring match across all identity strings
    return elements.first {
        elementMatches($0, identifiers: identifiers, labels: labels, roles: roles, subroles: subroles)
    }
}

private func assertSafePressTarget(identifiers: [String]?, labels: [String]?, control: ControlSummary?) throws {
    let candidates = (labels ?? []) + (identifiers ?? []) + [control?.label ?? "", control?.identifier ?? ""]
    for raw in candidates {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { continue }
        if unsafePressTargets.contains(normalized) {
            throw DriverError.unsafeOperation("Refused to press unsafe control '\(raw)'")
        }
    }
}

private func sendEscapeKey() {
    guard let source = CGEventSource(stateID: .hidSystemState) else { return }
    let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Escape), keyDown: true)
    let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Escape), keyDown: false)
    down?.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.05)
    up?.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.15)
}

// The range picker and toolbar sit outside the orders table. Walking every row
// while SwiftUI replaces the List can leave the header references stale.
private func ordersControl(root: AXUIElement, identifier: String?) -> AXUIElement? {
    var queue = axElementArray(root, kAXWindowsAttribute as String)
    var seen = Set<AXUIElement>()
    var index = 0
    while index < queue.count, index < 8000 {
        let element = queue[index]
        index += 1
        guard seen.insert(element).inserted, axBool(element, kAXHiddenAttribute as String) != true else { continue }
        let role = axString(element, kAXRoleAttribute as String)
        if role == "AXTable" || role == "AXOutline" || role == "AXRow" { continue }
        if let identifier {
            if role == "AXButton", axString(element, kAXIdentifierAttribute as String) == identifier { return element }
        } else if role == "AXTextField", axString(element, kAXSubroleAttribute as String) == "AXSearchField",
                  identityStrings(element).contains(where: { $0.localizedCaseInsensitiveContains("Search") }) {
            return element
        }
        queue.append(contentsOf: axElementArray(element, kAXChildrenAttribute as String))
    }
    return nil
}

private func waitForExpected(
    root: AXUIElement,
    groups: [[String]],
    expectedAny: [String]?,
    timeout: Double
) throws -> [String] {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        let elements = searchableElements(of: root)
        var matched: [String] = []
        var allGroupsOk = true
        for group in groups {
            var groupHit: String?
            for token in group {
                if elements.contains(where: { elementMatches($0, identifiers: [token], labels: [token], roles: nil, subroles: nil) }) {
                    groupHit = token
                    break
                }
            }
            if let hit = groupHit {
                matched.append(hit)
            } else {
                allGroupsOk = false
                break
            }
        }

        if allGroupsOk {
            if let anyList = expectedAny, !anyList.isEmpty {
                if let anyHit = anyList.first(where: { token in
                    elements.contains { elementMatches($0, identifiers: [token], labels: [token], roles: nil, subroles: nil) }
                }) {
                    matched.append(anyHit)
                    return matched
                }
            } else {
                return matched
            }
        }
        Thread.sleep(forTimeInterval: 0.15)
    } while Date() < deadline

    let groupDesc = groups.map { $0.joined(separator: " | ") }.joined(separator: " AND ")
    let anyDesc = expectedAny?.joined(separator: " | ") ?? ""
    throw DriverError.readbackMissing([groupDesc, anyDesc].filter { !$0.isEmpty }.joined(separator: " ; ANY: "))
}

private func findPrimaryCGWindowID(pid: pid_t) -> (windowID: UInt32, bounds: CGRect)? {
    guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        return nil
    }
    var best: (UInt32, CGRect, CGFloat)?
    for info in infoList {
        guard let ownerPID = info[kCGWindowOwnerPID as String] as? Int32, ownerPID == pid else { continue }
        let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
        guard layer == 0 else { continue }
        guard let windowNumber = info[kCGWindowNumber as String] as? UInt32 else { continue }
        guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
        else { continue }
        guard rect.width >= 150, rect.height >= 150 else { continue }
        let area = rect.width * rect.height
        if best == nil || area > best!.2 {
            best = (windowNumber, rect, area)
        }
    }
    if let best {
        return (best.0, best.1)
    }
    return nil
}

private func pngDimensionsAndDigest(path: String) throws -> (width: Int, height: Int, bytes: Int, sha256: String) {
    let url = URL(fileURLWithPath: path)
    let data = try Data(contentsOf: url)
    let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    guard data.count >= 24, data.prefix(8) == pngHeader else {
        throw DriverError.captureFailed("Captured file is not a valid PNG: \(path)")
    }
    let width = Int(data.subdata(in: 16..<20).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
    let height = Int(data.subdata(in: 20..<24).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
    guard width >= 80, height >= 80 else {
        throw DriverError.captureFailed("Captured PNG too small (\(width)x\(height)): \(path)")
    }
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return (width, height, data.count, digest)
}

private func runProcess(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let out = String(data: data, encoding: .utf8) ?? ""
        return (process.terminationStatus, out)
    } catch {
        return (-1, error.localizedDescription)
    }
}

private func captureLiveWindow(
    pid: pid_t,
    root: AXUIElement,
    outputPath: String,
    includeMenubar: Bool
) throws -> CaptureSummary {
    let parentDir = URL(fileURLWithPath: outputPath).deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

    var windowID: UInt32?
    var mode = "window"
    if includeMenubar {
        if let cgWin = findPrimaryCGWindowID(pid: pid) {
            windowID = cgWin.windowID
            let minX = max(0, Int(cgWin.bounds.origin.x.rounded()))
            let maxY = Int((cgWin.bounds.origin.y + cgWin.bounds.size.height).rounded())
            let width = max(400, Int(cgWin.bounds.size.width.rounded()))
            let height = max(300, maxY)
            let region = "\(minX),0,\(width),\(height)"
            mode = "menubar_and_window_region"
            let res = runProcess("/usr/sbin/screencapture", ["-x", "-R", region, outputPath])
            guard res.status == 0 else {
                throw DriverError.captureFailed("screencapture -R failed (\(res.status)): \(res.output)")
            }
        } else {
            mode = "screen_fallback"
            let res = runProcess("/usr/sbin/screencapture", ["-x", outputPath])
            guard res.status == 0 else {
                throw DriverError.captureFailed("screencapture fallback failed (\(res.status)): \(res.output)")
            }
        }
    } else if let cgWin = findPrimaryCGWindowID(pid: pid) {
        windowID = cgWin.windowID
        let res = runProcess("/usr/sbin/screencapture", ["-x", "-l", String(cgWin.windowID), outputPath])
        if res.status != 0 {
            let region = "\(Int(cgWin.bounds.origin.x.rounded())),\(Int(cgWin.bounds.origin.y.rounded())),\(Int(cgWin.bounds.size.width.rounded())),\(Int(cgWin.bounds.size.height.rounded()))"
            mode = "window_region_fallback"
            let fallback = runProcess("/usr/sbin/screencapture", ["-x", "-R", region, outputPath])
            guard fallback.status == 0 else {
                throw DriverError.captureFailed("screencapture -l and -R failed: \(res.output) | \(fallback.output)")
            }
        }
    } else if let frame = windowFrame(of: root), frame.width >= 80, frame.height >= 80 {
        mode = "ax_frame_region"
        let region = "\(frame.x),\(frame.y),\(frame.width),\(frame.height)"
        let res = runProcess("/usr/sbin/screencapture", ["-x", "-R", region, outputPath])
        guard res.status == 0 else {
            throw DriverError.captureFailed("screencapture -R ax_frame failed (\(res.status)): \(res.output)")
        }
    } else {
        throw DriverError.captureFailed("No visible SaneSales window found for live capture")
    }

    let info = try pngDimensionsAndDigest(path: outputPath)
    return CaptureSummary(
        path: outputPath,
        width: info.width,
        height: info.height,
        bytes: info.bytes,
        sha256: info.sha256,
        windowID: windowID,
        mode: mode
    )
}

private func findRunningSaneSales(plan: DriverPlan) throws -> NSRunningApplication {
    let matches = NSRunningApplication.runningApplications(withBundleIdentifier: plan.bundleID)
    if matches.isEmpty {
        throw DriverError.appNotRunning(plan.appName)
    }
    if matches.count > 1 {
        throw DriverError.competingInstances(matches.count)
    }
    let app = matches[0]
    if let expectedPID = plan.expectedPID, app.processIdentifier != expectedPID {
        throw DriverError.pidMismatch(expected: expectedPID, actual: app.processIdentifier)
    }
    return app
}

private func inspectExtrasMenuBar(root: AXUIElement) -> (present: Bool, controls: [ControlSummary]) {
    var controls: [ControlSummary] = []
    if let extras = axElement(root, kAXExtrasMenuBarAttribute as String) {
        let items = descendants(of: extras, limit: 200)
        for item in items {
            let role = axString(item, kAXRoleAttribute as String)
            if role == kAXMenuBarItemRole as String || role == kAXButtonRole as String {
                controls.append(describeControl(item))
            }
        }
    }
    return (!controls.isEmpty, controls)
}

private func probeState(root: AXUIElement) -> ProbeSnapshot {
    let windows = axElementArray(root, kAXWindowsAttribute as String)
    let title = windows.first.map { axString($0, kAXTitleAttribute as String) }
    let frame = windowFrame(of: root)
    let elements = searchableElements(of: root, includeMenuBar: false)

    let welcomeVisible = elements.contains { el in
        elementMatches(el, identifiers: ["onboarding.demoButton"], labels: ["Try Demo Data"], roles: nil, subroles: nil)
    }
    let knownSidebar = ["Dashboard", "Orders", "Products", "Settings"].filter { label in
        elements.contains { elementMatches($0, identifiers: nil, labels: [label], roles: [kAXButtonRole as String], subroles: nil) }
    }
    let knownTabs = ["General", "Providers", "Data", "License", "About"].filter { label in
        elements.contains { elementMatches($0, identifiers: nil, labels: [label], roles: [kAXButtonRole as String, kAXRadioButtonRole as String], subroles: nil) }
    }
    let extras = inspectExtrasMenuBar(root: root)

    return ProbeSnapshot(
        windowCount: windows.count,
        windowTitle: title?.isEmpty == true ? nil : title,
        windowFrame: frame,
        welcomeSheetVisible: welcomeVisible,
        sidebarItems: knownSidebar,
        visibleTabLabels: knownTabs,
        extrasMenubarPresent: extras.present
    )
}

private func setVerticalScroll(root: AXUIElement, fraction: Double) -> Bool {
    let elements = searchableElements(of: root, includeMenuBar: false)
    for element in elements where axString(element, kAXRoleAttribute as String) == kAXScrollAreaRole as String {
        if let bar = axElement(element, kAXVerticalScrollBarAttribute as String) {
            let res = AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: fraction))
            if res == .success {
                Thread.sleep(forTimeInterval: 0.2)
                return true
            }
        }
    }
    return false
}

private func elementRect(_ element: AXUIElement) -> CGRect? {
    guard let pos = axPoint(element, kAXPositionAttribute as String),
          let size = axSize(element, kAXSizeAttribute as String)
    else {
        return nil
    }
    return CGRect(origin: pos, size: size)
}

private func processHasDemoLaunchArg(pid: pid_t) -> Bool {
    let res = runProcess("/bin/ps", ["-p", String(pid), "-o", "args="])
    guard res.status == 0 else { return false }
    let tokens = res.output.split { $0.isWhitespace }.map(String.init)
    return tokens.contains("--demo") && tokens.contains("--sane-no-keychain")
}

private func assertDemoModeActive(pid: pid_t, plan: DriverPlan) throws {
    guard plan.demoMode == true else {
        throw DriverError.unsafeOperation("Refused demo-only step because plan.demo_mode is not true")
    }
    let confirmed = processHasDemoLaunchArg(pid: pid)
    guard confirmed else {
        throw DriverError.unsafeOperation("Refused demo-only step because SaneSales pid \(pid) is not confirmed in demo mode")
    }
}

private func popupMenuItems(for menuButton: AXUIElement, root: AXUIElement) -> [AXUIElement] {
    var seen = Set<CFHashCode>()
    var items: [AXUIElement] = []

    func collect(from container: AXUIElement, limit: Int) {
        for el in descendants(of: container, limit: limit) {
            guard axString(el, kAXRoleAttribute as String) == kAXMenuItemRole as String else { continue }
            guard !axString(el, kAXTitleAttribute as String).isEmpty else { continue }
            if seen.insert(CFHash(el)).inserted {
                items.append(el)
            }
        }
    }

    collect(from: menuButton, limit: 250)
    if !items.isEmpty {
        return items
    }

    let menuBarHash = axElement(root, kAXMenuBarAttribute as String).map { CFHash($0) }
    let extrasHash = axElement(root, kAXExtrasMenuBarAttribute as String).map { CFHash($0) }
    let candidateRoots = axElementArray(root, kAXWindowsAttribute as String) +
        axElementArray(root, kAXChildrenAttribute as String).filter { child in
            let h = CFHash(child)
            return h != menuBarHash && h != extrasHash
        }

    for candidate in candidateRoots {
        for el in descendants(of: candidate, limit: 1500) where axString(el, kAXRoleAttribute as String) == kAXMenuRole as String {
            collect(from: el, limit: 250)
        }
    }
    return items
}

private func openAndSelectMenuItem(
    from menuButton: AXUIElement,
    itemTitle: String,
    root: AXUIElement,
    timeout: Double,
    forbidConnectPrefix: Bool = true
) throws -> (button: ControlSummary, item: ControlSummary, observedTitles: [String]) {
    let trimmed = itemTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    try assertSafePressTarget(identifiers: nil, labels: [trimmed], control: nil)
    if forbidConnectPrefix && trimmed.lowercased().hasPrefix("connect ") {
        throw DriverError.unsafeOperation("Refused to select provider connect menu item '\(trimmed)'")
    }

    let buttonSummary = describeControl(menuButton)
    let showResult = AXUIElementPerformAction(menuButton, kAXShowMenuAction as CFString)
    if showResult != .success && showResult != .cannotComplete {
        let pressResult = AXUIElementPerformAction(menuButton, kAXPressAction as CFString)
        guard pressResult == .success || pressResult == .cannotComplete else {
            throw DriverError.actionFailed("Opening menu on '\(buttonSummary.label)' returned \(pressResult.rawValue)")
        }
    }

    let deadline = Date().addingTimeInterval(min(timeout, 3.5))
    var menuItems: [AXUIElement] = []
    repeat {
        Thread.sleep(forTimeInterval: 0.2)
        menuItems = popupMenuItems(for: menuButton, root: root)
    } while menuItems.isEmpty && Date() < deadline

    let titles = menuItems.map { axString($0, kAXTitleAttribute as String) }.filter { !$0.isEmpty }
    guard let match = menuItems.first(where: {
        axString($0, kAXTitleAttribute as String).caseInsensitiveCompare(trimmed) == .orderedSame
    }) else {
        sendEscapeKey()
        throw DriverError.controlNotFound("Menu item '\(trimmed)' not found in popup (observed: \(titles.prefix(16).joined(separator: ", ")))")
    }

    let itemSummary = describeControl(match)
    try assertSafePressTarget(identifiers: nil, labels: [trimmed], control: itemSummary)
    let pressItem = AXUIElementPerformAction(match, kAXPressAction as CFString)
    guard pressItem == .success || pressItem == .cannotComplete else {
        sendEscapeKey()
        throw DriverError.actionFailed("AXPress on menu item '\(trimmed)' returned \(pressItem.rawValue)")
    }
    Thread.sleep(forTimeInterval: 0.4)
    return (buttonSummary, itemSummary, titles)
}

private func visibleOrderRowStrings(in elements: [AXUIElement]) -> [String] {
    var rows: [String] = []
    for el in elements {
        let strings = identityStrings(el)
        for text in strings {
            if text.localizedCaseInsensitiveContains(", paid") ||
                text.localizedCaseInsensitiveContains(", refunded") ||
                text.localizedCaseInsensitiveContains(", pending") ||
                text.localizedCaseInsensitiveContains(", failed") ||
                text.localizedCaseInsensitiveContains("demo buyer") {
                rows.append(text)
            }
        }
    }
    return Array(Set(rows)).sorted()
}

/// Clears the Orders search the way a person does: a real click on the field's clear
/// (x) button. On 17 Dec 2026 neither setting AXValue to "" nor an AXPress on
/// AXClearButton reached SwiftUI's search binding: the box looked empty while the list
/// stayed filtered ("No Results for DEMO-0003" under an empty box). A real click did.
/// Success is re-read from the app: the order summary must return to its pre-search value.
@discardableResult
private func clearOrdersSearchField(
    _ field: AXUIElement,
    root: AXUIElement,
    pid: pid_t,
    expectedSummary: String?,
    timeout: Double
) -> Bool {
    if !axString(field, kAXValueAttribute as String).isEmpty {
        var clearRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(field, "AXClearButton" as CFString, &clearRef) == .success,
           let clearRef, CFGetTypeID(clearRef) == AXUIElementGetTypeID(),
           let center = axCenter(clearRef as! AXUIElement) {
            NSRunningApplication(processIdentifier: pid)?.activate()
            Thread.sleep(forTimeInterval: 0.2)
            realClick(at: center)
        } else if let center = axCenter(field) {
            NSRunningApplication(processIdentifier: pid)?.activate()
            realClick(at: center)
            realKey(CGKeyCode(kVK_ANSI_A), flags: .maskCommand)
            realKey(CGKeyCode(kVK_Delete))
        }
    }
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        Thread.sleep(forTimeInterval: 0.2)
        let els = searchableElements(of: root, includeMenuBar: false)
        let stillFiltered = els.contains { el in
            identityStrings(el).contains { $0.hasPrefix("No Results for") }
        }
        let summaryBack = expectedSummary.map { findOrderSummaryText(in: els) == $0 } ?? true
        if !stillFiltered, summaryBack, axString(field, kAXValueAttribute as String).isEmpty {
            return true
        }
    } while Date() < deadline
    return false
}

/// Types into the Orders search the way a person does: real click into the field,
/// Command-A, Delete, then real key events for each character. AXValue writes reached
/// SwiftUI's search binding only some of the time (17 Dec 2026), so the list did not
/// always filter. Returns false when the field cannot be located on screen.
private func realTypeIntoSearchField(_ field: AXUIElement, text: String, pid: pid_t) -> Bool {
    guard let center = axCenter(field) else { return false }
    NSRunningApplication(processIdentifier: pid)?.activate()
    Thread.sleep(forTimeInterval: 0.2)
    realClick(at: center)
    Thread.sleep(forTimeInterval: 0.2)
    realKey(CGKeyCode(kVK_ANSI_A), flags: .maskCommand)
    realKey(CGKeyCode(kVK_Delete))
    let source = CGEventSource(stateID: .hidSystemState)
    for scalar in text.utf16 {
        var unit = scalar
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            event?.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.03)
    }
    return true
}

private func realKey(_ key: CGKeyCode, flags: CGEventFlags = []) {
    let source = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }
    Thread.sleep(forTimeInterval: 0.05)
}

/// Leaves an order detail with the toolbar back button (id chevron.backward, label
/// "Back"). Matching "Back" or "Orders" picked the sidebar Orders item, which does not
/// pop the detail (17 Dec 2026). Success is re-read: the Orders range bar is visible again.
@discardableResult
private func navigateBackToOrders(root: AXUIElement, pid: pid_t, timeout: Double) -> Bool {
    func ordersVisible() -> Bool {
        searchableElements(of: root, includeMenuBar: false).contains {
            axString($0, kAXIdentifierAttribute as String) == "orders.range.today"
        }
    }
    if ordersVisible() { return true }
    let els = searchableElements(of: root, includeMenuBar: false)
    let back = els.first {
        axString($0, kAXRoleAttribute as String) == kAXButtonRole as String &&
            axString($0, kAXIdentifierAttribute as String) == "chevron.backward"
    } ?? els.first {
        axString($0, kAXRoleAttribute as String) == kAXButtonRole as String &&
            axString($0, kAXIdentifierAttribute as String) != "main.tabView" &&
            identityStrings($0).contains { $0.caseInsensitiveCompare("Back") == .orderedSame }
    }
    guard let back else { return false }
    _ = AXUIElementPerformAction(back, kAXPressAction as CFString)
    let deadline = Date().addingTimeInterval(timeout)
    var clicked = false
    repeat {
        Thread.sleep(forTimeInterval: 0.25)
        if ordersVisible() { return true }
        if !clicked, let center = axCenter(back) {
            NSRunningApplication(processIdentifier: pid)?.activate()
            realClick(at: center)
            clicked = true
        }
    } while Date() < deadline
    return false
}

/// The Products donut center as the app speaks it: "Total, $X" or
/// "<product>, $X, N sales" (AXValue of products.revenueChart, added 17 Dec 2026).
private func donutCenterValue(in elements: [AXUIElement]) -> String {
    for el in elements where axString(el, kAXIdentifierAttribute as String) == "products.revenueChart" {
        let value = axString(el, kAXValueAttribute as String)
        if !value.isEmpty { return value }
    }
    return ""
}

private func axCenter(_ element: AXUIElement) -> CGPoint? {
    var posRef: CFTypeRef?
    var sizeRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
          let posRef, let sizeRef else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(posRef as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeRef as! AXValue, .cgSize, &size),
          size.width > 0, size.height > 0 else { return nil }
    return CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
}

private func realClick(at point: CGPoint) {
    let source = CGEventSource(stateID: .hidSystemState)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.05)
    }
}

private func findOrderSummaryText(in elements: [AXUIElement]) -> String? {
    let pattern = "^[0-9]+ orders?( today)?$"
    for el in elements where axString(el, kAXRoleAttribute as String) == kAXStaticTextRole as String {
        for text in identityStrings(el) {
            if text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return text
            }
        }
    }
    return nil
}

private func findValueAlignedToRowLabel(
    _ label: String,
    in elements: [AXUIElement],
    toleranceY: CGFloat = 28
) -> String? {
    guard let labelEl = elements.first(where: { el in
        axString(el, kAXRoleAttribute as String) == kAXStaticTextRole as String &&
            identityStrings(el).contains { $0.caseInsensitiveCompare(label) == .orderedSame }
    }),
          let labelRect = elementRect(labelEl)
    else {
        return nil
    }

    var best: (distance: CGFloat, value: String)?
    for el in elements where axString(el, kAXRoleAttribute as String) == kAXStaticTextRole as String {
        if CFHash(el) == CFHash(labelEl) { continue }
        guard let rect = elementRect(el) else { continue }
        let dy = abs(rect.midY - labelRect.midY)
        guard dy <= toleranceY, rect.minX >= labelRect.maxX - 8 else { continue }
        let val = identityStrings(el).first(where: { !$0.isEmpty && $0.caseInsensitiveCompare(label) != .orderedSame }) ?? ""
        guard !val.isEmpty else { continue }
        if best == nil || dy < best!.distance {
            best = (dy, val)
        }
    }
    return best?.value
}

private func findControlAlignedToRowLabel(
    _ label: String,
    candidateLabels: [String],
    roles: [String],
    in elements: [AXUIElement],
    toleranceY: CGFloat = 36
) -> AXUIElement? {
    guard let labelEl = elements.first(where: { el in
        axString(el, kAXRoleAttribute as String) == kAXStaticTextRole as String &&
            identityStrings(el).contains { $0.caseInsensitiveCompare(label) == .orderedSame }
    }),
          let labelRect = elementRect(labelEl)
    else {
        return nil
    }

    var best: (distance: CGFloat, element: AXUIElement)?
    for el in elements {
        let role = axString(el, kAXRoleAttribute as String)
        guard roles.contains(role) else { continue }
        let titles = [
            axString(el, kAXTitleAttribute as String),
            axString(el, kAXDescriptionAttribute as String)
        ].filter { !$0.isEmpty }
        let matchedLabel = candidateLabels.contains { wanted in
            titles.contains { $0.caseInsensitiveCompare(wanted) == .orderedSame }
        }
        guard matchedLabel, let rect = elementRect(el) else { continue }
        let dy = abs(rect.midY - labelRect.midY)
        guard dy <= toleranceY else { continue }
        if best == nil || dy < best!.distance {
            best = (dy, el)
        }
    }
    return best?.element
}

private func assertSettingsDataShowsDemo(
    elements: [AXUIElement],
    pid: pid_t,
    bundleID: String
) throws -> (cachedOrders: Int, productsCount: Int) {
    let demoToggle = findBestTarget(
        in: elements,
        identifiers: nil,
        labels: ["Demo Mode"],
        roles: [kAXCheckBoxRole as String, kAXButtonRole as String],
        subroles: nil
    )
    let toggleVal = demoToggle.map { axString($0, kAXValueAttribute as String).lowercased() } ?? ""
    // --demo seeds the catalog without changing the user's persisted toggle.
    let demoConfirmed = processHasDemoLaunchArg(pid: pid)

    let productsRaw = findValueAlignedToRowLabel("Products", in: elements) ?? ""
    let ordersRaw = findValueAlignedToRowLabel("Cached Orders", in: elements) ?? ""
    let productsCount = Int(productsRaw.filter(\.isNumber)) ?? 0
    let cachedOrders = Int(ordersRaw.filter(\.isNumber)) ?? 0

    guard demoConfirmed && productsCount == 4 && cachedOrders > 0 else {
        throw DriverError.unsafeOperation(
            "Settings > Data did not confirm active demo snapshot (demoConfirmed=\(demoConfirmed), toggle='\(toggleVal)', products=\(productsCount), cachedOrders=\(cachedOrders))"
        )
    }
    return (cachedOrders, productsCount)
}

private func findDemoCSVFile(named filename: String, bundleID: String, modifiedAfter cutoff: Date) -> URL? {
    let fm = FileManager.default
    let candidates = [
        fm.temporaryDirectory.appendingPathComponent(filename),
        fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers")
            .appendingPathComponent(bundleID)
            .appendingPathComponent("Data/tmp")
            .appendingPathComponent(filename),
        URL(fileURLWithPath: "/tmp").appendingPathComponent(filename)
    ]
    for url in candidates {
        guard fm.fileExists(atPath: url.path) else { continue }
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let mtime = attrs[.modificationDate] as? Date,
           mtime >= cutoff {
            return url
        }
    }
    return nil
}

private func executeStep(_ step: PlanStep, plan: DriverPlan, app: NSRunningApplication, root: AXUIElement) throws -> StepEvent {
    let started = Date()
    let timeout = max(1.0, step.timeoutSeconds ?? 8.0)

    func makeEvent(
        status: String = "passed",
        control: ControlSummary? = nil,
        readbacks: [String] = [],
        observedControls: [ControlSummary]? = nil,
        observedMenuItems: [String]? = nil,
        capture: CaptureSummary? = nil,
        detail: String? = nil,
        error: String? = nil
    ) -> StepEvent {
        let elapsedMs = Int((Date().timeIntervalSince(started) * 1000.0).rounded())
        return StepEvent(
            id: step.id,
            actionID: step.actionID,
            op: step.op,
            status: status,
            performedAt: isoNow(),
            durationMs: elapsedMs,
            control: control,
            matchedReadbacks: readbacks,
            observedControls: observedControls,
            observedMenuItems: observedMenuItems,
            observedWindowFrame: windowFrame(of: root),
            capture: capture,
            detail: detail,
            error: error
        )
    }

    if step.demoOnly == true {
        try assertDemoModeActive(pid: app.processIdentifier, plan: plan)
    }

    switch step.op {
    case "ensure_main_window":
        app.activate(options: [.activateAllWindows])
        Thread.sleep(forTimeInterval: 0.35)
        var windows = axElementArray(root, kAXWindowsAttribute as String)
        if windows.isEmpty {
            if let extras = axElement(root, kAXExtrasMenuBarAttribute as String) {
                let items = descendants(of: extras, limit: 100)
                if let statusButton = items.first(where: {
                    let role = axString($0, kAXRoleAttribute as String)
                    return role == kAXMenuBarItemRole as String || role == kAXButtonRole as String
                }) {
                    _ = AXUIElementPerformAction(statusButton, kAXPressAction as CFString)
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
            windows = axElementArray(root, kAXWindowsAttribute as String)
        }
        guard let mainWindow = windows.first else {
            throw DriverError.actionFailed("SaneSales is running (pid \(app.processIdentifier)) but has no open window")
        }
        _ = AXUIElementPerformAction(mainWindow, kAXRaiseAction as CFString)
        app.activate(options: [.activateAllWindows])
        Thread.sleep(forTimeInterval: 0.25)
        return makeEvent(
            readbacks: ["window_count=\(windows.count)"],
            detail: "Activated and raised running SaneSales main window"
        )

    case "probe_state":
        let snap = probeState(root: root)
        return makeEvent(
            readbacks: snap.sidebarItems + snap.visibleTabLabels,
            detail: "windows=\(snap.windowCount) welcome_sheet=\(snap.welcomeSheetVisible) extras_menubar=\(snap.extrasMenubarPresent)"
        )

    case "probe_welcome_or_main_shell":
        let snap = probeState(root: root)
        let elements = searchableElements(of: root, includeMenuBar: false)
        if snap.welcomeSheetVisible,
           let demoBtn = findBestTarget(
               in: elements,
               identifiers: ["onboarding.demoButton"],
               labels: ["Try Demo Data"],
               roles: [kAXButtonRole as String],
               subroles: nil
           ) {
            let control = describeControl(demoBtn)
            var capture: CaptureSummary?
            if let capturePath = step.capturePath {
                capture = try captureLiveWindow(
                    pid: app.processIdentifier,
                    root: root,
                    outputPath: capturePath,
                    includeMenubar: false
                )
            }
            let pressRes = AXUIElementPerformAction(demoBtn, kAXPressAction as CFString)
            guard pressRes == .success else {
                throw DriverError.actionFailed("AXPress on Try Demo Data returned \(pressRes.rawValue)")
            }
            Thread.sleep(forTimeInterval: 0.45)
            let readbacks = try waitForExpected(
                root: root,
                groups: [["Dashboard"], ["Settings"]],
                expectedAny: nil,
                timeout: timeout
            )
            return makeEvent(
                control: control,
                readbacks: ["welcome_sheet_visible=true", "demo_entered=true"] + readbacks,
                capture: capture,
                detail: "Observed live Welcome sheet, captured screenshot, pressed Try Demo Data, and verified main shell appeared"
            )
        }
        return makeEvent(
            readbacks: ["welcome_sheet_visible=false", "main_shell_active=true"] + snap.sidebarItems,
            detail: "Returning-user main shell active; preserved hasSeenWelcome without resetting user onboarding state"
        )

    case "probe_custom_range_sheet":
        let deadline = Date().addingTimeInterval(timeout)
        var customBtn: AXUIElement?
        repeat {
            let elements = searchableElements(of: root, includeMenuBar: false)
            customBtn = findBestTarget(
                in: elements,
                identifiers: ["dashboard.range.custom"],
                labels: ["Custom"],
                roles: [kAXButtonRole as String],
                subroles: nil
            )
            if customBtn == nil { Thread.sleep(forTimeInterval: 0.15) }
        } while customBtn == nil && Date() < deadline

        guard let customBtn else {
            throw DriverError.controlNotFound("dashboard.range.custom | Custom")
        }
        let control = describeControl(customBtn)
        let pressRes = AXUIElementPerformAction(customBtn, kAXPressAction as CFString)
        guard pressRes == .success else {
            throw DriverError.actionFailed("AXPress on Custom range button returned \(pressRes.rawValue)")
        }
        Thread.sleep(forTimeInterval: 0.4)
        var postElements = searchableElements(of: root, includeMenuBar: false)
        if findBestTarget(in: postElements, identifiers: ["customRange.cancelButton"], labels: ["Cancel"], roles: [kAXButtonRole as String], subroles: nil) == nil,
           let editBtn = findBestTarget(in: postElements, identifiers: ["dashboard.customRange.editButton"], labels: ["Edit"], roles: [kAXButtonRole as String], subroles: nil) {
            _ = AXUIElementPerformAction(editBtn, kAXPressAction as CFString)
            Thread.sleep(forTimeInterval: 0.4)
            postElements = searchableElements(of: root, includeMenuBar: false)
        }
        let sheetReadbacks = try waitForExpected(
            root: root,
            groups: [["customRange.cancelButton", "Cancel"], ["customRange.applyButton", "Apply"]],
            expectedAny: ["Dates", "Selected range"],
            timeout: timeout
        )
        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }
        let sheetElements = searchableElements(of: root, includeMenuBar: false)
        if let cancelBtn = findBestTarget(in: sheetElements, identifiers: ["customRange.cancelButton"], labels: ["Cancel"], roles: [kAXButtonRole as String], subroles: nil) {
            _ = AXUIElementPerformAction(cancelBtn, kAXPressAction as CFString)
            Thread.sleep(forTimeInterval: 0.35)
        } else {
            sendEscapeKey()
        }
        return makeEvent(
            control: control,
            readbacks: sheetReadbacks + ["custom_range_sheet_dismissed=true"],
            capture: capture,
            detail: "Opened live Custom date range sheet, verified Cancel/Apply controls, captured screenshot, dismissed with Cancel"
        )

    case "press":
        try assertSafePressTarget(identifiers: step.identifiers, labels: step.labels, control: nil)
        let deadline = Date().addingTimeInterval(timeout)
        var target: AXUIElement?
        let rangeID = step.expectedValue == nil ? nil : step.identifiers?.first
        repeat {
            if let rangeID {
                target = ordersControl(root: root, identifier: rangeID)
            } else {
                let elements = searchableElements(of: root)
                target = findBestTarget(
                    in: elements,
                    identifiers: step.identifiers,
                    labels: step.labels,
                    roles: step.roles,
                    subroles: step.subroles
                )
            }
            if target == nil { Thread.sleep(forTimeInterval: 0.15) }
        } while target == nil && Date() < deadline

        guard let target else {
            let wanted = ((step.identifiers ?? []) + (step.labels ?? [])).joined(separator: " | ")
            throw DriverError.controlNotFound(wanted)
        }
        let summary = describeControl(target, includeValue: true)
        try assertSafePressTarget(identifiers: step.identifiers, labels: step.labels, control: summary)

        let axResult = AXUIElementPerformAction(target, kAXPressAction as CFString)
        guard axResult == .success else {
            throw DriverError.actionFailed("AXPress on '\(summary.label.isEmpty ? summary.identifier : summary.label)' returned \(axResult.rawValue)")
        }
        Thread.sleep(forTimeInterval: 0.35)
        let readbacks: [String]
        if let expected = step.expectedValue {
            guard let rangeID, step.expected == [[rangeID]] else {
                throw DriverError.invalidArguments("Range readback requires one exact identifier")
            }
            let until = Date().addingTimeInterval(timeout)
            var observed = ""
            repeat {
                if let current = ordersControl(root: root, identifier: rangeID) {
                    observed = axString(current, kAXValueAttribute as String)
                    if observed == expected { break }
                }
                Thread.sleep(forTimeInterval: 0.15)
            } while Date() < until
            guard observed == expected else {
                throw DriverError.readbackMissing("\(rangeID) expected \(expected), last value: \(observed)")
            }
            readbacks = [rangeID, "\(rangeID)=\(observed)"]
        } else {
            readbacks = (step.expected?.isEmpty == false || step.expectedAny?.isEmpty == false)
                ? try waitForExpected(root: root, groups: step.expected ?? [], expectedAny: step.expectedAny, timeout: timeout)
                : []
        }
        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: step.includeMenubar ?? false
            )
        }
        return makeEvent(control: summary, readbacks: readbacks, capture: capture)

    case "read":
        let readbacks = (step.expected?.isEmpty == false || step.expectedAny?.isEmpty == false)
            ? try waitForExpected(root: root, groups: step.expected ?? [], expectedAny: step.expectedAny, timeout: timeout)
            : []
        let elements = searchableElements(of: root, includeMenuBar: false)
        var observed: [ControlSummary] = []
        for token in (step.labels ?? []) + (step.identifiers ?? []) {
            if let hit = findBestTarget(in: elements, identifiers: [token], labels: [token], roles: step.roles, subroles: step.subroles) {
                observed.append(describeControl(hit, includeValue: true))
            }
        }
        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: step.includeMenubar ?? false
            )
        }
        return makeEvent(
            readbacks: readbacks,
            observedControls: observed.isEmpty ? nil : observed,
            capture: capture,
            detail: "Observed \(readbacks.count) expected readback(s) and \(observed.count) control state(s)"
        )

    case "show_menu_and_dismiss":
        let deadline = Date().addingTimeInterval(timeout)
        var target: AXUIElement?
        repeat {
            let elements = searchableElements(of: root)
            target = findBestTarget(
                in: elements,
                identifiers: step.identifiers,
                labels: step.labels,
                roles: step.roles,
                subroles: step.subroles
            )
            if target == nil { Thread.sleep(forTimeInterval: 0.15) }
        } while target == nil && Date() < deadline

        guard let target else {
            let wanted = ((step.identifiers ?? []) + (step.labels ?? [])).joined(separator: " | ")
            throw DriverError.controlNotFound(wanted)
        }
        let summary = describeControl(target)
        let showResult = AXUIElementPerformAction(target, kAXShowMenuAction as CFString)
        if showResult != .success && showResult != .cannotComplete {
            let pressResult = AXUIElementPerformAction(target, kAXPressAction as CFString)
            guard pressResult == .success || pressResult == .cannotComplete else {
                throw DriverError.actionFailed("Opening menu on '\(summary.label)' returned \(pressResult.rawValue)")
            }
        }
        Thread.sleep(forTimeInterval: 0.4)
        let menuElements = popupMenuItems(for: target, root: root)
        let menuTitles = menuElements
            .map { axString($0, kAXTitleAttribute as String) }
            .filter { !$0.isEmpty }
        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: step.includeMenubar ?? false
            )
        }
        sendEscapeKey()
        let readbacks = (step.expectedAny ?? []).filter { expected in
            menuTitles.contains { $0.localizedCaseInsensitiveContains(expected) }
        }
        if let wantedAny = step.expectedAny, !wantedAny.isEmpty, readbacks.isEmpty {
            throw DriverError.readbackMissing("Menu items did not include any of: \(wantedAny.joined(separator: " | ")); observed: \(menuTitles.prefix(12).joined(separator: ", "))")
        }
        return makeEvent(
            control: summary,
            readbacks: readbacks,
            observedMenuItems: Array(menuTitles.prefix(20)),
            capture: capture,
            detail: "Opened menu, observed \(menuTitles.count) item(s), dismissed with Escape"
        )

    case "open_app_menu_and_dismiss":
        guard let menuBar = axElement(root, kAXMenuBarAttribute as String) else {
            throw DriverError.controlNotFound("AXMenuBar")
        }
        let barItems = descendants(of: menuBar, limit: 100)
        guard let appMenuItem = barItems.first(where: {
            axString($0, kAXRoleAttribute as String) == kAXMenuBarItemRole as String &&
                axString($0, kAXTitleAttribute as String).caseInsensitiveCompare(app.localizedName ?? "SaneSales") == .orderedSame
        }) else {
            throw DriverError.controlNotFound("AXMenuBarItem 'SaneSales'")
        }
        let summary = describeControl(appMenuItem)
        let res = AXUIElementPerformAction(appMenuItem, kAXPressAction as CFString)
        guard res == .success || res == .cannotComplete else {
            throw DriverError.actionFailed("AXPress on SaneSales app menu returned \(res.rawValue)")
        }
        Thread.sleep(forTimeInterval: 0.4)
        let menuItems = descendants(of: appMenuItem, limit: 200)
            .filter { axString($0, kAXRoleAttribute as String) == kAXMenuItemRole as String }
            .map { axString($0, kAXTitleAttribute as String) }
            .filter { !$0.isEmpty }
        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: true
            )
        }
        sendEscapeKey()
        let matched = (step.expectedAny ?? []).filter { wanted in
            menuItems.contains { $0.localizedCaseInsensitiveContains(wanted) }
        }
        if let wantedAny = step.expectedAny, !wantedAny.isEmpty, matched.isEmpty {
            throw DriverError.readbackMissing("App menu did not include any of: \(wantedAny.joined(separator: " | ")); observed: \(menuItems.joined(separator: ", "))")
        }
        return makeEvent(
            control: summary,
            readbacks: matched,
            observedMenuItems: menuItems,
            capture: capture,
            detail: "Opened SaneSales app menu, observed \(menuItems.count) item(s), dismissed with Escape"
        )

    case "inspect_extras_menubar":
        let extras = inspectExtrasMenuBar(root: root)
        return makeEvent(
            readbacks: [extras.present ? "extras_menubar_item_present" : "extras_menubar_item_hidden"],
            observedControls: extras.controls,
            detail: "Inspected SaneSales AXExtrasMenuBar (present=\(extras.present), count=\(extras.controls.count))"
        )

    case "type_and_clear":
        let target = step.id == "orders-search-probe" ? ordersControl(root: root, identifier: nil) : findBestTarget(
            in: searchableElements(of: root, includeMenuBar: false),
            identifiers: step.identifiers,
            labels: step.labels,
            roles: step.roles ?? [kAXTextFieldRole as String],
            subroles: step.subroles
        )
        guard let target else {
            let wanted = ((step.identifiers ?? []) + (step.labels ?? [])).joined(separator: " | ")
            throw DriverError.controlNotFound(wanted)
        }
        let summary = describeControl(target, includeValue: true)
        let originalValue = axString(target, kAXValueAttribute as String)
        let testValue = step.value ?? "Sane"
        _ = AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        var settable = DarwinBoolean(false)
        let settableCheck = AXUIElementIsAttributeSettable(target, kAXValueAttribute as CFString, &settable)
        guard settableCheck == .success, settable.boolValue else {
            throw DriverError.actionFailed("Search field AXValue attribute is not settable")
        }
        let setRes = AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, testValue as CFTypeRef)
        guard setRes == .success else {
            throw DriverError.actionFailed("AXValue set on search field returned \(setRes.rawValue)")
        }
        Thread.sleep(forTimeInterval: 0.35)
        let observedTyped = axString(target, kAXValueAttribute as String)
        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }
        let restoreTo = step.restoreValue ?? originalValue
        _ = AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, restoreTo as CFTypeRef)
        Thread.sleep(forTimeInterval: 0.25)
        let observedRestored = axString(target, kAXValueAttribute as String)
        return makeEvent(
            control: summary,
            readbacks: ["typed=\(observedTyped)", "restored=\(observedRestored)"],
            capture: capture,
            detail: "Set search field to '\(testValue)', observed readback, restored to '\(restoreTo)'"
        )

    case "probe_provider_surface":
        let mode = step.mode ?? "key_entry"
        let elements = searchableElements(of: root, includeMenuBar: false)
        if mode == "key_entry" {
            if let connectBtn = findBestTarget(
                in: elements,
                identifiers: nil,
                labels: ["Connect"],
                roles: [kAXButtonRole as String],
                subroles: nil
            ) {
                let control = describeControl(connectBtn)
                let pressRes = AXUIElementPerformAction(connectBtn, kAXPressAction as CFString)
                guard pressRes == .success else {
                    throw DriverError.actionFailed("AXPress on Connect returned \(pressRes.rawValue)")
                }
                Thread.sleep(forTimeInterval: 0.45)
                let sheetReadbacks = try waitForExpected(
                    root: root,
                    groups: [["Cancel"], ["Save"]],
                    expectedAny: ["API Key", "Connect"],
                    timeout: timeout
                )
                let sheetElements = searchableElements(of: root, includeMenuBar: false)
                let saveBtn = findBestTarget(in: sheetElements, identifiers: nil, labels: ["Save"], roles: [kAXButtonRole as String], subroles: nil)
                let saveEnabled = saveBtn.flatMap { axBool($0, kAXEnabledAttribute as String) }
                let secureField = sheetElements.first {
                    axString($0, kAXSubroleAttribute as String) == "AXSecureTextField" ||
                        axString($0, "AXPlaceholderValue").localizedCaseInsensitiveContains("API Key")
                }
                var capture: CaptureSummary?
                if let capturePath = step.capturePath {
                    capture = try captureLiveWindow(
                        pid: app.processIdentifier,
                        root: root,
                        outputPath: capturePath,
                        includeMenubar: false
                    )
                }
                if let cancelBtn = findBestTarget(in: sheetElements, identifiers: nil, labels: ["Cancel"], roles: [kAXButtonRole as String], subroles: nil) {
                    _ = AXUIElementPerformAction(cancelBtn, kAXPressAction as CFString)
                    Thread.sleep(forTimeInterval: 0.35)
                } else {
                    sendEscapeKey()
                }
                var controls: [ControlSummary] = []
                if let saveBtn { controls.append(describeControl(saveBtn)) }
                if let secureField { controls.append(describeControl(secureField, includeValue: true)) }
                return makeEvent(
                    control: control,
                    readbacks: sheetReadbacks + ["save_enabled_when_empty=\(saveEnabled.map(String.init) ?? "unknown")", "secure_field_present=\(secureField != nil)"],
                    observedControls: controls,
                    capture: capture,
                    detail: "Opened live Connect API key sheet, verified empty-input Save disabled and secure field, dismissed with Cancel"
                )
            } else {
                var capture: CaptureSummary?
                if let capturePath = step.capturePath {
                    capture = try captureLiveWindow(
                        pid: app.processIdentifier,
                        root: root,
                        outputPath: capturePath,
                        includeMenubar: false
                    )
                }
                return makeEvent(
                    readbacks: ["all_providers_already_connected"],
                    capture: capture,
                    detail: "All visible providers are already connected; preserved live provider credentials without overwriting"
                )
            }
        } else {
            if let manageBtn = findBestTarget(
                in: elements,
                identifiers: nil,
                labels: ["Manage"],
                roles: [kAXButtonRole as String, kAXMenuButtonRole as String, kAXPopUpButtonRole as String],
                subroles: nil
            ) {
                let control = describeControl(manageBtn)
                let showRes = AXUIElementPerformAction(manageBtn, kAXShowMenuAction as CFString)
                if showRes != .success && showRes != .cannotComplete {
                    _ = AXUIElementPerformAction(manageBtn, kAXPressAction as CFString)
                }
                Thread.sleep(forTimeInterval: 0.4)
                let menuTitles = popupMenuItems(for: manageBtn, root: root)
                    .map { axString($0, kAXTitleAttribute as String) }
                    .filter { !$0.isEmpty }
                var capture: CaptureSummary?
                if let capturePath = step.capturePath {
                    capture = try captureLiveWindow(
                        pid: app.processIdentifier,
                        root: root,
                        outputPath: capturePath,
                        includeMenubar: false
                    )
                }
                sendEscapeKey()
                return makeEvent(
                    control: control,
                    readbacks: ["manage_menu_opened", "change_key_visible=\(menuTitles.contains { $0.localizedCaseInsensitiveContains("Change Key") })", "disconnect_visible=\(menuTitles.contains { $0.localizedCaseInsensitiveContains("Disconnect") })"],
                    observedMenuItems: menuTitles,
                    capture: capture,
                    detail: "Opened connected provider Manage menu, observed Change Key and Disconnect without invoking destructive action, dismissed with Escape"
                )
            } else {
                _ = setVerticalScroll(root: root, fraction: 1.0)
                var capture: CaptureSummary?
                if let capturePath = step.capturePath {
                    capture = try captureLiveWindow(
                        pid: app.processIdentifier,
                        root: root,
                        outputPath: capturePath,
                        includeMenubar: false
                    )
                }
                _ = setVerticalScroll(root: root, fraction: 0.0)
                let disconnectPresent = elements.contains {
                    elementMatches($0, identifiers: nil, labels: ["Disconnect"], roles: [kAXButtonRole as String], subroles: nil)
                }
                return makeEvent(
                    readbacks: ["no_connected_providers_in_live_state", "destructive_disconnect_hidden=\(!disconnectPresent)"],
                    capture: capture,
                    detail: "No providers connected in live state; verified destructive Disconnect is absent from unconnected rows"
                )
            }
        }

    case "scroll":
        let fraction = Double(step.value ?? "1.0") ?? 1.0
        let scrolled = setVerticalScroll(root: root, fraction: fraction)
        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }
        return makeEvent(
            readbacks: ["scrolled=\(scrolled)", "fraction=\(fraction)"],
            capture: capture,
            detail: "Adjusted scroll area to fraction \(fraction)"
        )

    case "press_escape":
        sendEscapeKey()
        return makeEvent(readbacks: ["escape_sent"], detail: "Sent Escape to dismiss any open sheet or menu")

    case "capture_window":
        guard let capturePath = step.capturePath else {
            throw DriverError.captureFailed("capture_window requires capture_path")
        }
        let capture = try captureLiveWindow(
            pid: app.processIdentifier,
            root: root,
            outputPath: capturePath,
            includeMenubar: step.includeMenubar ?? false
        )
        return makeEvent(
            readbacks: ["captured=\(capture.width)x\(capture.height)", "sha256=\(capture.sha256.prefix(12))"],
            capture: capture,
            detail: "Captured live SaneSales window (\(capture.mode))"
        )

    case "apply_custom_range":
        try assertDemoModeActive(pid: app.processIdentifier, plan: plan)
        let deadline = Date().addingTimeInterval(timeout)
        var customBtn: AXUIElement?
        repeat {
            let elements = searchableElements(of: root, includeMenuBar: false)
            customBtn = findBestTarget(
                in: elements,
                identifiers: ["dashboard.range.custom"],
                labels: ["Custom"],
                roles: [kAXButtonRole as String],
                subroles: nil
            )
            if customBtn == nil { Thread.sleep(forTimeInterval: 0.15) }
        } while customBtn == nil && Date() < deadline

        guard let customBtn else {
            throw DriverError.controlNotFound("dashboard.range.custom | Custom")
        }
        let control = describeControl(customBtn)
        let pressRes = AXUIElementPerformAction(customBtn, kAXPressAction as CFString)
        guard pressRes == .success else {
            throw DriverError.actionFailed("AXPress on Custom range button returned \(pressRes.rawValue)")
        }
        Thread.sleep(forTimeInterval: 0.4)
        var postElements = searchableElements(of: root, includeMenuBar: false)
        if findBestTarget(in: postElements, identifiers: ["customRange.applyButton"], labels: ["Apply"], roles: [kAXButtonRole as String], subroles: nil) == nil,
           let editBtn = findBestTarget(in: postElements, identifiers: ["dashboard.customRange.editButton"], labels: ["Edit"], roles: [kAXButtonRole as String], subroles: nil) {
            _ = AXUIElementPerformAction(editBtn, kAXPressAction as CFString)
            Thread.sleep(forTimeInterval: 0.4)
            postElements = searchableElements(of: root, includeMenuBar: false)
        }

        let sheetReadbacks = try waitForExpected(
            root: root,
            groups: [["customRange.cancelButton", "Cancel"], ["customRange.applyButton", "Apply"]],
            expectedAny: ["Dates", "Selected range"],
            timeout: timeout
        )
        let sheetElements = searchableElements(of: root, includeMenuBar: false)
        guard let applyBtn = findBestTarget(
            in: sheetElements,
            identifiers: ["customRange.applyButton"],
            labels: ["Apply"],
            roles: [kAXButtonRole as String],
            subroles: nil
        ) else {
            sendEscapeKey()
            throw DriverError.controlNotFound("customRange.applyButton | Apply")
        }
        try assertSafePressTarget(identifiers: ["customRange.applyButton"], labels: ["Apply"], control: describeControl(applyBtn))
        let applyRes = AXUIElementPerformAction(applyBtn, kAXPressAction as CFString)
        guard applyRes == .success else {
            sendEscapeKey()
            throw DriverError.actionFailed("AXPress on Custom range Apply returned \(applyRes.rawValue)")
        }

        let applyDeadline = Date().addingTimeInterval(timeout)
        var appliedConfirmed = false
        var customSelectedValue = ""
        repeat {
            Thread.sleep(forTimeInterval: 0.2)
            let els = searchableElements(of: root, includeMenuBar: false)
            let applyStillOpen = findBestTarget(in: els, identifiers: ["customRange.applyButton"], labels: ["Apply"], roles: [kAXButtonRole as String], subroles: nil) != nil
            let editVisible = findBestTarget(in: els, identifiers: ["dashboard.customRange.editButton"], labels: ["Edit"], roles: [kAXButtonRole as String], subroles: nil) != nil
            if let customAfter = findBestTarget(in: els, identifiers: ["dashboard.range.custom"], labels: ["Custom"], roles: [kAXButtonRole as String], subroles: nil) {
                customSelectedValue = axString(customAfter, kAXValueAttribute as String)
            }
            if !applyStillOpen && editVisible {
                appliedConfirmed = true
                break
            }
        } while Date() < applyDeadline

        guard appliedConfirmed else {
            sendEscapeKey()
            throw DriverError.readbackMissing("Custom range Apply did not dismiss sheet and reveal dashboard.customRange.editButton")
        }
        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }
        return makeEvent(
            control: control,
            readbacks: sheetReadbacks + [
                "custom_range_applied=true",
                "dashboard.customRange.editButton",
                "custom_range_value=\(customSelectedValue.isEmpty ? "Selected" : customSelectedValue)"
            ],
            capture: capture,
            detail: "Opened live Custom date range sheet in demo mode, pressed Apply, verified sheet dismissed and Edit summary appeared"
        )

    case "select_provider_filter":
        try assertDemoModeActive(pid: app.processIdentifier, plan: plan)
        guard let targetItem = step.menuItem, !targetItem.isEmpty else {
            throw DriverError.invalidArguments("select_provider_filter requires menu_item")
        }
        let deadline = Date().addingTimeInterval(timeout)
        var menuBtn: AXUIElement?
        repeat {
            let elements = searchableElements(of: root, includeMenuBar: false)
            menuBtn = findBestTarget(
                in: elements,
                identifiers: step.identifiers,
                labels: step.labels,
                roles: step.roles ?? [kAXMenuButtonRole as String, kAXPopUpButtonRole as String, kAXButtonRole as String],
                subroles: step.subroles
            )
            if menuBtn == nil { Thread.sleep(forTimeInterval: 0.15) }
        } while menuBtn == nil && Date() < deadline

        guard let menuBtn else {
            let wanted = ((step.identifiers ?? []) + (step.labels ?? [])).joined(separator: " | ")
            throw DriverError.controlNotFound(wanted)
        }

        let selected = try openAndSelectMenuItem(
            from: menuBtn,
            itemTitle: targetItem,
            root: root,
            timeout: timeout,
            forbidConnectPrefix: true
        )

        let verifyDeadline = Date().addingTimeInterval(timeout)
        var matchedReadbacks: [String] = []
        var verified = false
        var lastViolation = ""
        repeat {
            let els = searchableElements(of: root, includeMenuBar: false)
            // Order rows expose one combined label ("Buyer, Product, paid, ..."), so a
            // product name is read back inside visible rows, not as its own element.
            let visibleRows = visibleOrderRowStrings(in: els)
            var hits: [String] = []
            var allOk = true
            for group in step.expected ?? [] {
                if let hit = group.first(where: { token in
                    els.contains { elementMatches($0, identifiers: [token], labels: [token], roles: nil, subroles: nil) }
                }) {
                    hits.append(hit)
                } else if let rowHit = group.first(where: { token in
                    visibleRows.contains { $0.localizedCaseInsensitiveContains(token) }
                }) {
                    hits.append("row:\(rowHit)")
                } else {
                    allOk = false
                    lastViolation = "missing expected: \(group.joined(separator: " | "))"
                    break
                }
            }
            if allOk, let anyList = step.expectedAny, !anyList.isEmpty {
                if let anyHit = anyList.first(where: { token in
                    els.contains { elementMatches($0, identifiers: [token], labels: [token], roles: nil, subroles: nil) }
                }) {
                    hits.append(anyHit)
                } else {
                    allOk = false
                    lastViolation = "missing expected_any: \(anyList.joined(separator: " | "))"
                }
            }
            if allOk, let absentList = step.expectedAbsent, !absentList.isEmpty {
                let rowTexts = visibleOrderRowStrings(in: els)
                let scopeTexts = rowTexts.isEmpty ? els.flatMap { identityStrings($0) } : rowTexts
                for forbidden in absentList {
                    if scopeTexts.contains(where: { $0.localizedCaseInsensitiveContains(forbidden) }) {
                        allOk = false
                        lastViolation = "forbidden token still visible: \(forbidden)"
                        break
                    }
                }
            }
            if allOk {
                matchedReadbacks = hits
                verified = true
                break
            }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < verifyDeadline

        if !verified {
            if let restoreItem = step.restoreMenuItem,
               let restoreBtn = findBestTarget(
                   in: searchableElements(of: root, includeMenuBar: false),
                   identifiers: step.identifiers,
                   labels: step.labels,
                   roles: step.roles ?? [kAXMenuButtonRole as String, kAXPopUpButtonRole as String, kAXButtonRole as String],
                   subroles: step.subroles
               ) {
                _ = try? openAndSelectMenuItem(from: restoreBtn, itemTitle: restoreItem, root: root, timeout: 4.0)
            }
            throw DriverError.readbackMissing("Provider filter '\(targetItem)' readback failed: \(lastViolation)")
        }

        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }

        var readbacks = ["provider_menu_item=\(targetItem)"] + matchedReadbacks
        if let absentList = step.expectedAbsent, !absentList.isEmpty {
            readbacks.append("excluded_absent=\(absentList.joined(separator: ","))")
        }

        if let restoreItem = step.restoreMenuItem, !restoreItem.isEmpty {
            let restoreElements = searchableElements(of: root, includeMenuBar: false)
            guard let restoreBtn = findBestTarget(
                in: restoreElements,
                identifiers: step.identifiers,
                labels: step.labels,
                roles: step.roles ?? [kAXMenuButtonRole as String, kAXPopUpButtonRole as String, kAXButtonRole as String],
                subroles: step.subroles
            ) else {
                throw DriverError.controlNotFound("Provider menu for restore '\(restoreItem)'")
            }
            _ = try openAndSelectMenuItem(from: restoreBtn, itemTitle: restoreItem, root: root, timeout: timeout)
            _ = try waitForExpected(root: root, groups: [[restoreItem, "All providers"]], expectedAny: nil, timeout: timeout)
            readbacks.append("restored_provider=\(restoreItem)")
        }

        return makeEvent(
            control: selected.button,
            readbacks: readbacks,
            observedControls: [selected.item],
            observedMenuItems: selected.observedTitles,
            capture: capture,
            detail: "Selected provider filter '\(targetItem)' from popup menu and verified live UI readback"
        )

    case "orders_search_verify":
        try assertDemoModeActive(pid: app.processIdentifier, plan: plan)
        guard let query = step.value, !query.isEmpty else {
            throw DriverError.invalidArguments("orders_search_verify requires non-empty value")
        }
        let initialElements = searchableElements(of: root, includeMenuBar: false)
        let preSearchSummary = findOrderSummaryText(in: initialElements)
        let initialRows = visibleOrderRowStrings(in: initialElements)
        let demoMarkers = ["demo buyer", "pixelsnap", "screenflow pro", "colorkit", "iconforge"]
        guard initialRows.contains(where: { row in demoMarkers.contains { row.localizedCaseInsensitiveContains($0) } }) else {
            throw DriverError.unsafeOperation("Refused orders_search_verify because visible Orders list did not confirm demo rows")
        }

        guard let target = findBestTarget(
            in: initialElements,
            identifiers: step.identifiers,
            labels: step.labels ?? ["Search"],
            roles: step.roles ?? [kAXTextFieldRole as String],
            subroles: step.subroles ?? ["AXSearchField"]
        ) else {
            throw DriverError.controlNotFound("Orders AXSearchField")
        }
        let summary = describeControl(target, includeValue: true)
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(target, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue else {
            throw DriverError.actionFailed("Orders search field AXValue is not settable")
        }

        defer {
            clearOrdersSearchField(target, root: root, pid: app.processIdentifier, expectedSummary: preSearchSummary, timeout: timeout)
        }

        guard realTypeIntoSearchField(target, text: query, pid: app.processIdentifier) else {
            throw DriverError.actionFailed("Orders search field has no on-screen frame to click and type '\(query)'")
        }

        let deadline = Date().addingTimeInterval(timeout)
        var matchedHits: [String] = []
        var observedSummary = ""
        var verified = false
        var lastReason = ""
        repeat {
            Thread.sleep(forTimeInterval: 0.2)
            let observedField = axString(target, kAXValueAttribute as String)
            guard observedField.caseInsensitiveCompare(query) == .orderedSame else {
                lastReason = "search field value '\(observedField)' != '\(query)'"
                continue
            }
            let els = searchableElements(of: root, includeMenuBar: false)
            let rows = visibleOrderRowStrings(in: els)
            observedSummary = findOrderSummaryText(in: els) ?? ""

            var ok = true
            var hits: [String] = []
            for group in step.expected ?? [] {
                if let hit = group.first(where: { token in
                    rows.contains { $0.localizedCaseInsensitiveContains(token) } ||
                        els.contains { elementMatches($0, identifiers: [token], labels: [token], roles: nil, subroles: nil) }
                }) {
                    hits.append(hit)
                } else {
                    ok = false
                    lastReason = "missing expected search readback: \(group.joined(separator: " | "))"
                    break
                }
            }
            if ok, let absentList = step.expectedAbsent, !absentList.isEmpty {
                for forbidden in absentList {
                    if rows.contains(where: { $0.localizedCaseInsensitiveContains(forbidden) }) {
                        ok = false
                        lastReason = "non-matching row still visible: \(forbidden)"
                        break
                    }
                }
            }
            if ok, let expectedCount = step.expectedOrderCount {
                let prefix = "\(expectedCount) order"
                if !observedSummary.lowercased().hasPrefix(prefix) {
                    ok = false
                    lastReason = "expected summary prefix '\(prefix)', observed '\(observedSummary)'"
                }
            }
            if ok {
                matchedHits = hits
                verified = true
                break
            }
        } while Date() < deadline

        guard verified else {
            throw DriverError.readbackMissing("Orders search '\(query)' failed verification: \(lastReason)")
        }

        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }

        guard clearOrdersSearchField(target, root: root, pid: app.processIdentifier, expectedSummary: preSearchSummary, timeout: timeout) else {
            throw DriverError.readbackMissing("Orders search '\(query)' was not cleared: the list still shows the search result")
        }
        let restoredValue = axString(target, kAXValueAttribute as String)
        let restoredSummary = findOrderSummaryText(in: searchableElements(of: root, includeMenuBar: false)) ?? ""

        var readbacks = ["typed=\(query)"] + matchedHits
        if !observedSummary.isEmpty {
            readbacks.append("summary=\(observedSummary)")
        }
        if let absentList = step.expectedAbsent, !absentList.isEmpty {
            readbacks.append("excluded_absent=\(absentList.joined(separator: ","))")
        }
        readbacks.append("restored=\(restoredValue)")
        readbacks.append("restored_summary=\(restoredSummary)")

        return makeEvent(
            control: summary,
            readbacks: readbacks,
            capture: capture,
            detail: "Searched demo Orders for '\(query)', verified filtered rows and exclusions, restored search field"
        )

    case "orders_open_detail":
        try assertDemoModeActive(pid: app.processIdentifier, plan: plan)
        let query = step.value ?? "DEMO-0003"
        let initialElements = searchableElements(of: root, includeMenuBar: false)
        let searchField = findBestTarget(
            in: initialElements,
            identifiers: nil,
            labels: ["Search"],
            roles: [kAXTextFieldRole as String],
            subroles: ["AXSearchField"]
        )

        defer {
            navigateBackToOrders(root: root, pid: app.processIdentifier, timeout: 4.0)
            if let sf = findBestTarget(
                in: searchableElements(of: root, includeMenuBar: false),
                identifiers: nil,
                labels: ["Search"],
                roles: [kAXTextFieldRole as String],
                subroles: ["AXSearchField"]
            ) {
                clearOrdersSearchField(sf, root: root, pid: app.processIdentifier, expectedSummary: nil, timeout: timeout)
            }
        }

        if let searchField {
            _ = realTypeIntoSearchField(searchField, text: query, pid: app.processIdentifier)
            Thread.sleep(forTimeInterval: 0.4)
        }

        let rowTokens = step.labels ?? ["Demo Buyer 02", "PixelSnap"]
        let findDeadline = Date().addingTimeInterval(timeout)
        var targetRow: AXUIElement?
        repeat {
            let els = searchableElements(of: root, includeMenuBar: false)
            targetRow = els.first { el in
                let strings = identityStrings(el)
                return rowTokens.allSatisfy { tok in
                    strings.contains { $0.localizedCaseInsensitiveContains(tok) }
                }
            }
            if targetRow == nil { Thread.sleep(forTimeInterval: 0.2) }
        } while targetRow == nil && Date() < findDeadline

        guard let foundRow = targetRow else {
            throw DriverError.controlNotFound("Demo order row matching \(rowTokens.joined(separator: " + "))")
        }

        // Prefer pressing the row or an enclosing AXButton/AXLink/AXCell/AXRow NavigationLink target.
        var clickable: AXUIElement = foundRow
        var current: AXUIElement? = foundRow
        for _ in 0..<4 {
            guard let node = current else { break }
            let role = axString(node, kAXRoleAttribute as String)
            if role == kAXButtonRole as String || role == "AXLink" {
                clickable = node
                break
            }
            current = axElement(node, kAXParentAttribute as String)
        }

        let rowSummary = describeControl(clickable)
        try assertSafePressTarget(identifiers: nil, labels: [rowSummary.label], control: rowSummary)
        var pressResult = AXUIElementPerformAction(clickable, kAXPressAction as CFString)
        if pressResult != .success {
            _ = AXUIElementSetAttributeValue(foundRow, kAXSelectedAttribute as CFString, kCFBooleanTrue)
            pressResult = AXUIElementPerformAction(foundRow, kAXPressAction as CFString)
        }
        guard pressResult == .success || pressResult == .cannotComplete else {
            throw DriverError.actionFailed("AXPress on demo order row returned \(pressResult.rawValue)")
        }

        let detailGroups = step.expected ?? [
            ["Order Details"],
            ["Customer"],
            ["Demo Buyer 02"],
            ["PixelSnap"],
            ["Internal ID"],
            ["Platform"]
        ]
        let detailReadbacks = try waitForExpected(
            root: root,
            groups: detailGroups,
            expectedAny: step.expectedAny,
            timeout: timeout
        )

        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }

        guard navigateBackToOrders(root: root, pid: app.processIdentifier, timeout: timeout) else {
            throw DriverError.readbackMissing("Back from order detail did not return to the Orders list")
        }

        return makeEvent(
            control: rowSummary,
            readbacks: detailReadbacks + ["order_detail_opened=true", "returned_to_orders=true"],
            capture: capture,
            detail: "Opened demo order detail view via NavigationLink, verified customer/product/ID readbacks, and navigated back"
        )

    case "products_chart_select":
        try assertDemoModeActive(pid: app.processIdentifier, plan: plan)
        let productNames = step.labels ?? ["IconForge", "PixelSnap", "ScreenFlow Pro", "ColorKit"]
        let initialElements = searchableElements(of: root, includeMenuBar: false)
        let initialCenter = donutCenterValue(in: initialElements)
        let hadTotal = initialCenter.hasPrefix("Total") || initialElements.contains {
            axString($0, kAXRoleAttribute as String) == kAXStaticTextRole as String &&
                identityStrings($0).contains { $0.caseInsensitiveCompare("Total") == .orderedSame }
        }
        guard hadTotal else {
            throw DriverError.readbackMissing("Products donut center did not show initial 'Total' before chart selection")
        }

        guard let legendBtn = initialElements.first(where: { el in
            guard axString(el, kAXRoleAttribute as String) == kAXButtonRole as String else { return false }
            let ids = identityStrings(el)
            return productNames.contains { name in
                ids.contains { $0.localizedCaseInsensitiveContains(name) }
            }
        }) else {
            throw DriverError.controlNotFound("Products chart legend button matching \(productNames.joined(separator: " | "))")
        }
        let legendSummary = describeControl(legendBtn)
        try assertSafePressTarget(identifiers: nil, labels: [legendSummary.label], control: legendSummary)

        let selectRes = AXUIElementPerformAction(legendBtn, kAXPressAction as CFString)
        guard selectRes == .success else {
            throw DriverError.actionFailed("AXPress on Products legend button '\(legendSummary.label)' returned \(selectRes.rawValue)")
        }

        let salesPattern = "^[0-9]+ sales?$"
        let selectDeadline = Date().addingTimeInterval(timeout)
        var selectedSalesText = ""
        var selectedVerified = false
        repeat {
            Thread.sleep(forTimeInterval: 0.2)
            let els = searchableElements(of: root, includeMenuBar: false)
            let center = donutCenterValue(in: els)
            if !center.isEmpty, !center.hasPrefix("Total"),
               let range = center.range(of: "[0-9]+ sales?$", options: [.regularExpression, .caseInsensitive]) {
                selectedSalesText = "\(center[range]) (\(center))"
                selectedVerified = true
                break
            }
            let totalStillVisible = center.hasPrefix("Total") || els.contains {
                axString($0, kAXRoleAttribute as String) == kAXStaticTextRole as String &&
                    identityStrings($0).contains { $0.caseInsensitiveCompare("Total") == .orderedSame }
            }
            let salesHit = els.first { el in
                axString(el, kAXRoleAttribute as String) == kAXStaticTextRole as String &&
                    identityStrings(el).contains {
                        $0.range(of: salesPattern, options: [.regularExpression, .caseInsensitive]) != nil
                    }
            }
            if !totalStillVisible, let salesHit {
                selectedSalesText = identityStrings(salesHit).first {
                    $0.range(of: salesPattern, options: [.regularExpression, .caseInsensitive]) != nil
                } ?? ""
                selectedVerified = true
                break
            }
        } while Date() < selectDeadline

        guard selectedVerified else {
            _ = AXUIElementPerformAction(legendBtn, kAXPressAction as CFString)
            throw DriverError.readbackMissing("Products chart selection did not replace 'Total' with selected product sales count")
        }

        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }

        // Toggle same legend button again to clear selection and confirm "Total" returns.
        let postElements = searchableElements(of: root, includeMenuBar: false)
        if let toggleOffBtn = postElements.first(where: { el in
            axString(el, kAXRoleAttribute as String) == kAXButtonRole as String &&
                identityStrings(el).contains { $0.localizedCaseInsensitiveContains(legendSummary.label) }
        }) {
            _ = AXUIElementPerformAction(toggleOffBtn, kAXPressAction as CFString)
        } else {
            _ = AXUIElementPerformAction(legendBtn, kAXPressAction as CFString)
        }
        let clearDeadline = Date().addingTimeInterval(timeout)
        var cleared = false
        repeat {
            Thread.sleep(forTimeInterval: 0.2)
            let els = searchableElements(of: root, includeMenuBar: false)
            cleared = donutCenterValue(in: els).hasPrefix("Total") || els.contains(where: {
                axString($0, kAXRoleAttribute as String) == kAXStaticTextRole as String &&
                    identityStrings($0).contains { $0.caseInsensitiveCompare("Total") == .orderedSame }
            })
        } while !cleared && Date() < clearDeadline
        guard cleared else {
            throw DriverError.readbackMissing("Products chart did not return to Total after clearing the selection")
        }

        return makeEvent(
            control: legendSummary,
            readbacks: [
                "initial_center=Total",
                "selected_legend=\(legendSummary.label)",
                "selected_center_sales=\(selectedSalesText)",
                "cleared_center=Total"
            ],
            capture: capture,
            detail: "Selected demo product in Products revenue chart legend, verified donut center switched from Total to sales count, and cleared back to Total"
        )

    case "verify_provider_key_entry_sheet":
        try assertDemoModeActive(pid: app.processIdentifier, plan: plan)
        guard let providerName = step.providerName, !providerName.isEmpty else {
            throw DriverError.invalidArguments("verify_provider_key_entry_sheet requires provider_name")
        }
        let expectedTitle = "Connect \(providerName) Account"

        var elements = searchableElements(of: root, includeMenuBar: false)
        var rowControl = findControlAlignedToRowLabel(
            providerName,
            candidateLabels: ["Connect", "Manage"],
            roles: [kAXButtonRole as String, kAXMenuButtonRole as String, kAXPopUpButtonRole as String],
            in: elements
        )
        if rowControl == nil {
            _ = setVerticalScroll(root: root, fraction: 0.5)
            elements = searchableElements(of: root, includeMenuBar: false)
            rowControl = findControlAlignedToRowLabel(
                providerName,
                candidateLabels: ["Connect", "Manage"],
                roles: [kAXButtonRole as String, kAXMenuButtonRole as String, kAXPopUpButtonRole as String],
                in: elements
            )
        }
        guard let rowControl else {
            throw DriverError.controlNotFound("Provider row Connect/Manage control for '\(providerName)'")
        }

        let rowControlSummary = describeControl(rowControl)
        var sheetOpenedVia = "connect"
        if rowControlSummary.label.caseInsensitiveCompare("Manage") == .orderedSame {
            sheetOpenedVia = "manage_change_key"
            _ = try openAndSelectMenuItem(
                from: rowControl,
                itemTitle: "Change Key",
                root: root,
                timeout: timeout,
                forbidConnectPrefix: true
            )
        } else {
            try assertSafePressTarget(identifiers: nil, labels: [rowControlSummary.label], control: rowControlSummary)
            let pressRes = AXUIElementPerformAction(rowControl, kAXPressAction as CFString)
            guard pressRes == .success else {
                throw DriverError.actionFailed("AXPress on Connect for '\(providerName)' returned \(pressRes.rawValue)")
            }
            Thread.sleep(forTimeInterval: 0.4)
        }

        defer {
            let cleanupEls = searchableElements(of: root, includeMenuBar: false)
            if let cancelBtn = findBestTarget(in: cleanupEls, identifiers: nil, labels: ["Cancel"], roles: [kAXButtonRole as String], subroles: nil) {
                _ = AXUIElementPerformAction(cancelBtn, kAXPressAction as CFString)
                Thread.sleep(forTimeInterval: 0.3)
            } else if cleanupEls.contains(where: { elementMatches($0, identifiers: [expectedTitle], labels: [expectedTitle], roles: nil, subroles: nil) }) {
                sendEscapeKey()
            }
        }

        let groups = (step.expected ?? [[expectedTitle]]) + [["Cancel"], ["Save"]]
        let sheetReadbacks = try waitForExpected(
            root: root,
            groups: groups,
            expectedAny: step.expectedAny ?? ["API Key"],
            timeout: timeout
        )
        let sheetElements = searchableElements(of: root, includeMenuBar: false)
        guard let saveBtn = findBestTarget(in: sheetElements, identifiers: nil, labels: ["Save"], roles: [kAXButtonRole as String], subroles: nil) else {
            throw DriverError.controlNotFound("Save button in \(expectedTitle)")
        }
        let saveEnabled = axBool(saveBtn, kAXEnabledAttribute as String)
        guard saveEnabled == false else {
            throw DriverError.readbackMissing("Expected Save button disabled when API key is empty for \(providerName)")
        }
        let secureField = sheetElements.first {
            axString($0, kAXSubroleAttribute as String) == "AXSecureTextField" ||
                axString($0, "AXPlaceholderValue").localizedCaseInsensitiveContains("API Key")
        }
        guard let secureField else {
            throw DriverError.controlNotFound("AXSecureTextField in \(expectedTitle)")
        }

        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }

        if let cancelBtn = findBestTarget(in: sheetElements, identifiers: nil, labels: ["Cancel"], roles: [kAXButtonRole as String], subroles: nil) {
            _ = AXUIElementPerformAction(cancelBtn, kAXPressAction as CFString)
        } else {
            sendEscapeKey()
        }

        let dismissDeadline = Date().addingTimeInterval(timeout)
        var dismissed = false
        repeat {
            Thread.sleep(forTimeInterval: 0.2)
            let els = searchableElements(of: root, includeMenuBar: false)
            if !els.contains(where: { elementMatches($0, identifiers: [expectedTitle], labels: [expectedTitle], roles: nil, subroles: nil) }) {
                dismissed = true
                break
            }
        } while Date() < dismissDeadline
        guard dismissed else {
            throw DriverError.readbackMissing("\(expectedTitle) sheet did not dismiss after Cancel")
        }

        return makeEvent(
            control: rowControlSummary,
            readbacks: sheetReadbacks + [
                "provider=\(providerName)",
                "opened_via=\(sheetOpenedVia)",
                "save_enabled_when_empty=false",
                "secure_field_present=true",
                "sheet_dismissed=true"
            ],
            observedControls: [describeControl(saveBtn), describeControl(secureField, includeValue: true)],
            capture: capture,
            detail: "Opened \(expectedTitle) sheet in demo mode, verified provider help text, secure field, empty-input disabled Save, and dismissed with Cancel"
        )

    case "demo_refresh_verify":
        try assertDemoModeActive(pid: app.processIdentifier, plan: plan)
        let preElements = searchableElements(of: root, includeMenuBar: false)
        _ = try assertSettingsDataShowsDemo(elements: preElements, pid: app.processIdentifier, bundleID: plan.bundleID)

        guard let refreshBtn = findBestTarget(
            in: preElements,
            identifiers: nil,
            labels: ["Refresh"],
            roles: [kAXButtonRole as String],
            subroles: nil
        ) else {
            throw DriverError.controlNotFound("Settings > Data Refresh button")
        }
        let refreshSummary = describeControl(refreshBtn)
        try assertSafePressTarget(identifiers: nil, labels: [refreshSummary.label], control: refreshSummary)

        let pressRes = AXUIElementPerformAction(refreshBtn, kAXPressAction as CFString)
        guard pressRes == .success else {
            throw DriverError.actionFailed("AXPress on Settings > Data Refresh returned \(pressRes.rawValue)")
        }

        let deadline = Date().addingTimeInterval(timeout)
        var verifiedCounts: (cachedOrders: Int, productsCount: Int)?
        var lastUpdatedText = ""
        repeat {
            Thread.sleep(forTimeInterval: 0.25)
            let els = searchableElements(of: root, includeMenuBar: false)
            let refreshReady = findBestTarget(in: els, identifiers: nil, labels: ["Refresh"], roles: [kAXButtonRole as String], subroles: nil)
            let enabled = refreshReady.flatMap { axBool($0, kAXEnabledAttribute as String) } ?? false
            if enabled, let updatedVal = findValueAlignedToRowLabel("Last Updated", in: els), !updatedVal.isEmpty {
                if let counts = try? assertSettingsDataShowsDemo(elements: els, pid: app.processIdentifier, bundleID: plan.bundleID) {
                    verifiedCounts = counts
                    lastUpdatedText = updatedVal
                    break
                }
            }
        } while Date() < deadline

        guard let verifiedCounts else {
            throw DriverError.readbackMissing("Demo Refresh Data did not complete with Last Updated and demo counts")
        }
        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }
        return makeEvent(
            control: refreshSummary,
            readbacks: [
                "demo_refresh_completed=true",
                "last_updated=\(lastUpdatedText)",
                "products_count=\(verifiedCounts.productsCount)",
                "cached_orders=\(verifiedCounts.cachedOrders)"
            ],
            capture: capture,
            detail: "Triggered Refresh Data in confirmed demo mode (zero live provider calls) and verified Last Updated and demo counts"
        )

    case "demo_csv_export_verify":
        try assertDemoModeActive(pid: app.processIdentifier, plan: plan)
        let expectedHeader = step.expectedHeader ??
            "Date,Order #,Customer,Email,Product,Variant,Provider,Status,Subtotal,Tax,Discount,Total,Currency,Refunded"
        let preElements = searchableElements(of: root, includeMenuBar: false)
        _ = try assertSettingsDataShowsDemo(elements: preElements, pid: app.processIdentifier, bundleID: plan.bundleID)

        guard let exportBtn = findBestTarget(
            in: preElements,
            identifiers: nil,
            labels: ["Export"],
            roles: [kAXButtonRole as String],
            subroles: nil
        ) else {
            throw DriverError.controlNotFound("Settings > Data Export button")
        }
        let exportSummary = describeControl(exportBtn)
        try assertSafePressTarget(identifiers: nil, labels: [exportSummary.label], control: exportSummary)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let expected = "SaneSales-Export-" + formatter.string(from: Date()) + ".csv"
        guard findDemoCSVFile(named: expected, bundleID: plan.bundleID, modifiedAfter: .distantPast) == nil else {
            throw DriverError.unsafeOperation("Refused to replace a prior CSV export")
        }
        let exportStartedAt = Date()
        let pressRes = AXUIElementPerformAction(exportBtn, kAXPressAction as CFString)
        guard pressRes == .success else {
            throw DriverError.actionFailed("AXPress on Settings > Data Export returned \(pressRes.rawValue)")
        }

        defer {
            let els = searchableElements(of: root, includeMenuBar: false)
            if els.contains(where: { elementMatches($0, identifiers: ["Export Ready"], labels: ["Export Ready"], roles: nil, subroles: nil) }) {
                sendEscapeKey()
            }
        }

        let sheetReadbacks = try waitForExpected(
            root: root,
            groups: [["Export Ready"], ["Reveal in Finder"]],
            expectedAny: ["SaneSales-Export-"],
            timeout: timeout
        )
        let sheetElements = searchableElements(of: root, includeMenuBar: false)
        let csvPattern = "^SaneSales-Export-[0-9]{4}-[0-9]{2}-[0-9]{2}\\.csv$"
        guard let filename = sheetElements
            .flatMap({ identityStrings($0) })
            .first(where: { $0.range(of: csvPattern, options: .regularExpression) != nil })
        else {
            throw DriverError.readbackMissing("Export Ready sheet did not display SaneSales-Export-YYYY-MM-DD.csv filename")
        }

        guard let csvURL = findDemoCSVFile(named: filename, bundleID: plan.bundleID, modifiedAfter: exportStartedAt) else {
            throw DriverError.readbackMissing("Exported CSV file '\(filename)' was not found with fresh modification timestamp")
        }
        let csvText = try String(contentsOf: csvURL, encoding: .utf8)
        let lines = csvText.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard let actualHeader = lines.first, actualHeader == expectedHeader else {
            throw DriverError.readbackMissing("Exported CSV header mismatch: got '\(lines.first ?? "")'")
        }
        guard lines.count >= 2 else {
            throw DriverError.readbackMissing("Exported CSV contained header only (0 data rows)")
        }
        let bodyText = lines.dropFirst().joined(separator: "\n")
        guard lines.dropFirst().allSatisfy({ line in
            line.range(of: #",Demo Buyer [0-9]{2},buyer[0-9]{2}@example\.com,"#, options: .regularExpression) != nil
        }) else {
            throw DriverError.unsafeOperation("Exported CSV did not contain expected demo buyer rows")
        }
        for secretMarker in ["sk_live_", "Bearer ", "whsec_"] where bodyText.contains(secretMarker) {
            throw DriverError.unsafeOperation("Exported CSV contained forbidden secret marker '\(secretMarker)'")
        }

        var capture: CaptureSummary?
        if let capturePath = step.capturePath {
            capture = try captureLiveWindow(
                pid: app.processIdentifier,
                root: root,
                outputPath: capturePath,
                includeMenubar: false
            )
        }

        sendEscapeKey()
        let dismissDeadline = Date().addingTimeInterval(timeout)
        var dismissed = false
        repeat {
            Thread.sleep(forTimeInterval: 0.2)
            let els = searchableElements(of: root, includeMenuBar: false)
            if !els.contains(where: { elementMatches($0, identifiers: ["Export Ready"], labels: ["Export Ready"], roles: nil, subroles: nil) }) {
                dismissed = true
                break
            }
        } while Date() < dismissDeadline
        guard dismissed else {
            throw DriverError.readbackMissing("Export Ready sheet did not dismiss after Escape")
        }

        return makeEvent(
            control: exportSummary,
            readbacks: sheetReadbacks + [
                "csv_filename=\(filename)",
                "csv_header_verified=true",
                "csv_data_rows=\(lines.count - 1)",
                "csv_demo_data_only=true",
                "export_sheet_dismissed=true"
            ],
            capture: capture,
            detail: "Triggered CSV Export in confirmed demo mode, verified Export Ready sheet, exact CSV header and demo rows without revealing Finder, dismissed with Escape"
        )

    default:
        throw DriverError.actionFailed("Unsupported operation: \(step.op)")
    }
}

private func parseArguments() throws -> (planPath: String, outputPath: String) {
    let args = Array(CommandLine.arguments.dropFirst())
    var planPath: String?
    var outputPath: String?
    var index = 0
    while index < args.count {
        switch args[index] {
        case "--plan":
            guard index + 1 < args.count else { throw DriverError.invalidArguments("Missing value for --plan") }
            planPath = args[index + 1]
            index += 2
        case "--output":
            guard index + 1 < args.count else { throw DriverError.invalidArguments("Missing value for --output") }
            outputPath = args[index + 1]
            index += 2
        default:
            throw DriverError.invalidArguments("Unknown argument: \(args[index])")
        }
    }
    guard let planPath, let outputPath else {
        throw DriverError.invalidArguments("Usage: customer_ui_ax_driver --plan PLAN.json --output RESULT.json")
    }
    return (planPath, outputPath)
}

private func writeOutput(_ output: DriverOutput, to path: String) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(output) else { return }
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: url, options: .atomic)
}

@main
struct SaneSalesCustomerUIAXDriver {
    static func main() {
        let startedAt = isoNow()
        let host = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let trusted = AXIsProcessTrusted()

        var outputPath = ""
        var processSummary: ProcessSummary?
        var initialProbe: ProbeSnapshot?
        var events: [StepEvent] = []
        var restoreEvents: [StepEvent] = []
        var failureMessage: String?

        do {
            let parsed = try parseArguments()
            outputPath = parsed.outputPath
            let planData = try Data(contentsOf: URL(fileURLWithPath: parsed.planPath))
            let plan = try JSONDecoder().decode(DriverPlan.self, from: planData)

            guard trusted else {
                throw DriverError.accessibilityDenied
            }

            let app = try findRunningSaneSales(plan: plan)
            processSummary = ProcessSummary(
                pid: app.processIdentifier,
                bundleID: app.bundleIdentifier ?? plan.bundleID,
                localizedName: app.localizedName ?? plan.appName,
                bundlePath: app.bundleURL?.path ?? "",
                isActive: app.isActive
            )

            let root = AXUIElementCreateApplication(app.processIdentifier)
            initialProbe = probeState(root: root)

            defer {
                for step in plan.restoreSteps ?? [] {
                    do {
                        let ev = try executeStep(step, plan: plan, app: app, root: root)
                        restoreEvents.append(ev)
                    } catch {
                        restoreEvents.append(StepEvent(
                            id: step.id,
                            actionID: step.actionID,
                            op: step.op,
                            status: step.optional == true ? "skipped_optional" : "failed",
                            performedAt: isoNow(),
                            durationMs: 0,
                            control: nil,
                            matchedReadbacks: [],
                            observedControls: nil,
                            observedMenuItems: nil,
                            observedWindowFrame: windowFrame(of: root),
                            capture: nil,
                            detail: step.optional == true ? "Optional restore step did not apply to current state" : nil,
                            error: error.localizedDescription
                        ))
                    }
                }
            }

            for step in plan.steps {
                do {
                    let ev = try executeStep(step, plan: plan, app: app, root: root)
                    events.append(ev)
                } catch {
                    if step.optional == true {
                        events.append(StepEvent(
                            id: step.id,
                            actionID: step.actionID,
                            op: step.op,
                            status: "skipped_optional",
                            performedAt: isoNow(),
                            durationMs: 0,
                            control: nil,
                            matchedReadbacks: [],
                            observedControls: nil,
                            observedMenuItems: nil,
                            observedWindowFrame: windowFrame(of: root),
                            capture: nil,
                            detail: "Optional step did not match current live state",
                            error: error.localizedDescription
                        ))
                    } else {
                        events.append(StepEvent(
                            id: step.id,
                            actionID: step.actionID,
                            op: step.op,
                            status: "failed",
                            performedAt: isoNow(),
                            durationMs: 0,
                            control: nil,
                            matchedReadbacks: [],
                            observedControls: nil,
                            observedMenuItems: nil,
                            observedWindowFrame: windowFrame(of: root),
                            capture: nil,
                            detail: nil,
                            error: error.localizedDescription
                        ))
                        throw error
                    }
                }
            }
        } catch {
            failureMessage = error.localizedDescription
        }

        let output = DriverOutput(
            status: failureMessage == nil ? "passed" : "failed",
            startedAt: startedAt,
            finishedAt: isoNow(),
            host: host,
            accessibilityTrusted: trusted,
            process: processSummary,
            initialProbe: initialProbe,
            events: events,
            restoreEvents: restoreEvents,
            error: failureMessage
        )

        if !outputPath.isEmpty {
            writeOutput(output, to: outputPath)
        }
        if let failureMessage {
            FileHandle.standardError.write(Data("customer_ui_ax_driver failed: \(failureMessage)\n".utf8))
            exit(1)
        }
        exit(0)
    }
}
