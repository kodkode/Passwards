// Drives the running "Passwards Test" app through Accessibility, like a person
// would. It looks the app up by the test bundle ID, so it can't touch the real one.
//   swiftc scripts/drive-test-app.swift -o drive
//   drive tree | press "Edit" | set "Search" "text" | type "text" | key cmd+f
//         | click x y | rclick x y (no menus; use context "Work") | dclick x y | drag x y x2 y2 | menu File "Import…" | shot out.png | front
// Coordinates are points from the main window's top-left. press/set match a whole
// label first, then part of one; add #2 for the second match.
import AppKit
import ApplicationServices

let bundleID = "com.michael.passwards.uitest"
func fail(_ message: String) -> Never { print("FAIL: \(message)"); exit(1) }
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { fail("test app not running") }
// Behind the lock screen there are no windows, only confusing leftovers.
if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true { fail("the screen is locked") }
let pid = app.processIdentifier
let root = AXUIElementCreateApplication(pid)

/// What `walk` has read of the element it is visiting, all in one question. While
/// something moves in the window, the app answers only once per picture it draws, and
/// one question per attribute would take longer than a short notice shows.
let walkNames = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute,
                 kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXChildrenAttribute]
var visited: (element: AXUIElement, values: [String: AnyObject])?
func readAll(_ element: AXUIElement) {
    var list: CFArray?
    visited = nil
    guard AXUIElementCopyMultipleAttributeValues(element, walkNames as CFArray, [], &list) == .success,
          let values = list as? [AnyObject], values.count == walkNames.count else { return } // then one by one
    // An attribute the element doesn't have comes back as an error value.
    let present = zip(walkNames, values).filter { CFGetTypeID($1) != AXValueGetTypeID() || AXValueGetType($1 as! AXValue) != .axError }
    visited = (element, Dictionary(uniqueKeysWithValues: present.map { ($0, $1) }))
}
func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    if let visited, CFEqual(visited.element, element), walkNames.contains(name) { return visited.values[name] }
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func string(_ element: AXUIElement, _ name: String) -> String {
    let value = attribute(element, name)
    return (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
}
func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func frame(_ element: AXUIElement) -> CGRect {
    var point = CGPoint.zero, size = CGSize.zero
    if let p = attribute(element, kAXPositionAttribute) { AXValueGetValue(p as! AXValue, .cgPoint, &point) }
    if let s = attribute(element, kAXSizeAttribute) { AXValueGetValue(s as! AXValue, .cgSize, &size) }
    return CGRect(origin: point, size: size)
}
func names(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute, kAXValueAttribute]
        .map { string(element, $0) }.filter { !$0.isEmpty }
}
func windows() -> [AXUIElement] { attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] }
func mainWindow() -> AXUIElement {
    guard let window = windows().max(by: { frame($0).width * frame($0).height < frame($1).width * frame($1).height }) else { fail("no window") }
    return window
}
func walk(_ element: AXUIElement, depth: Int = 0, _ visit: (AXUIElement, Int) -> Void) {
    guard depth < 45 else { return }
    readAll(element)
    let below = children(element)
    visit(element, depth)
    visited = nil // whoever asks later gets the current state
    for child in below { walk(child, depth: depth + 1, visit) }
}
func find(_ query: String, roles: Set<String>? = nil) -> AXUIElement {
    var label = query, index = 0
    if let hash = query.lastIndex(of: "#"), let n = Int(query[query.index(after: hash)...]) { label = String(query[..<hash]); index = n - 1 }
    var exact: [AXUIElement] = [], partial: [AXUIElement] = []
    for window in windows() {
        walk(window) { element, _ in
            if let roles, !roles.contains(string(element, kAXRoleAttribute)) { return }
            let all = names(element)
            if all.contains(label) { exact.append(element) }
            else if all.contains(where: { $0.localizedCaseInsensitiveContains(label) }) { partial.append(element) }
        }
    }
    let matches = exact + partial
    guard matches.indices.contains(index) else { fail("nothing matches “\(query)”") }
    return matches[index]
}
/// The app's own menus. The Apple menu is left out: it lists the user's recent
/// files and holds Restart and Shut Down.
func appMenus() -> [AXUIElement] {
    guard let bar = attribute(root, kAXMenuBarAttribute) else { fail("no menu bar") }
    return children(bar as! AXUIElement).filter { string($0, kAXTitleAttribute) != "Apple" }
}
func front() {
    app.activate()
    for _ in 0..<20 where !app.isActive { usleep(50_000) }
}
func mouse(_ point: CGPoint, right: Bool = false, count: Int = 1) {
    front()
    // Clicks go to the screen, so make sure the test app is what's under the point.
    var hit: AXUIElement?
    AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
    var owner: pid_t = 0
    if let hit { AXUIElementGetPid(hit, &owner) }
    guard owner == pid else { fail("another app is in front at \(point)") }
    let (down, up): (CGEventType, CGEventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
    for n in 1...count {
        for type in [down, up] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: right ? .right : .left)!
            event.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            event.postToPid(pid)
            usleep(40_000)
        }
    }
}
let keyCodes: [String: CGKeyCode] = ["return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126,
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
    "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33,
    "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "\\": 42]
func key(_ combo: String) {
    let parts = combo.lowercased().split(separator: "+").map(String.init)
    guard let code = keyCodes[parts.last ?? ""] else { fail("unknown key \(combo)") }
    var flags: CGEventFlags = []
    for part in parts.dropLast() {
        switch part { case "cmd": flags.insert(.maskCommand); case "shift": flags.insert(.maskShift)
        case "opt": flags.insert(.maskAlternate); case "ctrl": flags.insert(.maskControl); default: fail("unknown modifier \(part)") }
    }
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = flags
        event.postToPid(pid)
        usleep(20_000)
    }
}
func type(_ text: String) {
    for character in text {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)!
            let units = Array(String(character).utf16)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.postToPid(pid)
            usleep(6_000)
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail("no command") }
func number(_ index: Int) -> CGFloat { CGFloat(Double(arguments[index]) ?? 0) }
func point(_ index: Int) -> CGPoint {
    let origin = frame(mainWindow()).origin
    return CGPoint(x: origin.x + number(index), y: origin.y + number(index + 1))
}
switch command {
case "tree":
    for window in windows() {
        let origin = frame(window).origin
        walk(window) { element, depth in
            let role = string(element, kAXRoleAttribute).replacingOccurrences(of: "AX", with: "")
            let label = names(element).map { $0.prefix(70) }.joined(separator: " | ").replacingOccurrences(of: "\n", with: "⏎")
            if label.isEmpty && ["Group", "Unknown", "ScrollBar", "Splitter"].contains(role) { return }
            let f = frame(element)
            let off = (attribute(element, kAXEnabledAttribute) as? Bool) == false ? " (disabled)" : ""
            print(String(repeating: " ", count: min(depth, 14)) + "\(role) \(label)\(off) @\(Int(f.minX - origin.x)),\(Int(f.minY - origin.y)) \(Int(f.width))x\(Int(f.height))")
        }
    }
case "press":
    let element = find(arguments[1], roles: ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXDisclosureTriangle", "AXLink"])
    guard (attribute(element, kAXEnabledAttribute) as? Bool) != false else { fail("“\(arguments[1])” is disabled") }
    let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
    // cannotComplete: it opened a menu or modal. failure: the button went away
    // because it worked (Edit, Save…). The caller checks the outcome either way.
    guard [.success, .cannotComplete, .failure, .attributeUnsupported].contains(result) else { fail("press returned \(result.rawValue)") }
case "context": // opens the element's right-click menu; "press" then picks from it
    let element = find(arguments[1])
    front()
    AXUIElementPerformAction(element, "AXShowMenu" as CFString)
case "set":
    let element = find(arguments[1], roles: ["AXTextField", "AXTextArea", "AXSecureTextField", "AXComboBox"])
    front()
    AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    usleep(150_000)
    key("cmd+a"); usleep(60_000); key("delete"); usleep(60_000); type(arguments[2])
case "type": front(); type(arguments[1])
case "key": front(); key(arguments[1])
case "click": mouse(point(1))
case "rclick": mouse(point(1), right: true)
case "dclick": mouse(point(1), count: 2)
case "drag":
    let (from, to) = (point(1), point(3))
    front()
    for (type, step) in [(CGEventType.leftMouseDown, 0.0)] + (1...12).map({ (.leftMouseDragged, Double($0) / 12) }) + [(.leftMouseUp, 1)] {
        let at = CGPoint(x: from.x + (to.x - from.x) * step, y: from.y + (to.y - from.y) * step)
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)!.postToPid(pid)
        usleep(30_000)
    }
case "menu":
    var level = appMenus()
    var current: AXUIElement?
    for title in arguments.dropFirst() {
        guard let next = level.first(where: { string($0, kAXTitleAttribute) == title }) else { fail("no menu item “\(title)”") }
        current = next
        level = children(next).flatMap(children) // item → its menu → that menu's items
    }
    guard let current, (attribute(current, kAXEnabledAttribute) as? Bool) != false else { fail("menu item is disabled") }
    front()
    AXUIElementPerformAction(current, kAXPressAction as CFString)
case "menus":
    for menu in appMenus() {
        walk(menu) { element, depth in
            let title = string(element, kAXTitleAttribute)
            guard !title.isEmpty else { return }
            let off = (attribute(element, kAXEnabledAttribute) as? Bool) == false ? " (disabled)" : ""
            print(String(repeating: " ", count: depth) + title + off + " " + string(element, "AXMenuItemCmdChar"))
        }
    }
case "front": front()
case "shot":
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    // shot <file> [part of the window's title]
    let mine = list.filter {
        ($0["kCGWindowOwnerPID"] as? pid_t) == pid && ($0["kCGWindowLayer"] as? Int ?? 99) < 30
            && (arguments.count < 3 || ($0["kCGWindowName"] as? String ?? "").localizedCaseInsensitiveContains(arguments[2]))
    }
    let area = { (w: [String: Any]) -> CGFloat in CGRect(dictionaryRepresentation: w["kCGWindowBounds"] as! CFDictionary).map { $0.width * $0.height } ?? 0 }
    guard let window = mine.max(by: { area($0) < area($1) }), let id = window["kCGWindowNumber"] as? Int else { fail("no window on screen") }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    task.arguments = ["-x", "-o", "-l", "\(id)", arguments[1]]
    try! task.run(); task.waitUntilExit()
default: fail("unknown command \(command)")
}
