import AppKit
import ApplicationServices

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, "AXChildren") as? [AXUIElement] ?? [] }
func find(_ element: AXUIElement, depth: Int = 0, predicate: (AXUIElement) -> Bool) -> AXUIElement? {
    guard depth < 15 else { return nil }
    if predicate(element) { return element }
    for child in children(element) { if let found = find(child, depth: depth + 1, predicate: predicate) { return found } }
    return nil
}
let pid = Int32(CommandLine.arguments[1])!
let executable = CommandLine.arguments[2]
guard let application = NSRunningApplication(processIdentifier: pid),
      application.executableURL?.path == executable,
      executable.contains("/private/HT"), executable.hasSuffix("/Helpers/HaoGouInputGuard.app/Contents/MacOS/HaoGouInputGuard"),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { exit(78) }
let root = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(root, 0.2)
guard let sheet = find(root, predicate: { attribute($0, "AXRole") as? String == "AXSheet" }),
      let outline = find(sheet, predicate: { attribute($0, "AXRole") as? String == "AXOutline" && attribute($0, "AXDescription") as? String == "list view" }),
      let row = children(outline).first(where: { row in
          find(row, predicate: { element in
              let value = attribute(element, "AXValue") as? String
              return value == "GuardFixture" || value == "GuardFixture.app"
          }) != nil
      }),
      let button = find(sheet, predicate: { attribute($0, "AXRole") as? String == "AXButton" && ["Open", "打开"].contains(attribute($0, "AXTitle") as? String ?? "") })
else { exit(79) }
let selected = AXUIElementSetAttributeValue(row, "AXSelected" as CFString, kCFBooleanTrue) == .success
let confirmed = selected && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
    AXUIElementPerformAction(button, "AXPress" as CFString) == .success
print("{\"fixture_selected\":\(selected),\"confirmation_pressed\":\(confirmed)}")
exit(confirmed ? 0 : 80)
