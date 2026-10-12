import AppKit
import ApplicationServices
import Foundation

guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first else { exit(3) }
let root = AXUIElementCreateApplication(app.processIdentifier)
func attribute(_ element: AXUIElement, _ key: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}
var visited = Set<CFHashCode>()
var editButtons = [AXUIElement]()
var addButtons = [AXUIElement]()
var languageRows = [AXUIElement]()
func visit(_ element: AXUIElement, _ depth: Int) {
    guard depth < 24, visited.count < 12000, visited.insert(CFHash(element)).inserted else { return }
    let role = attribute(element, kAXRoleAttribute) as? String ?? ""
    let title = attribute(element, kAXTitleAttribute) as? String ?? ""
    let description = attribute(element, kAXDescriptionAttribute) as? String ?? ""
    let identifier = attribute(element, kAXIdentifierAttribute) as? String ?? ""
    if role == kAXButtonRole && ([title, description].contains(where: { $0.contains("编辑") || $0.contains("添加") }) || identifier.contains("Input") || identifier.contains("TextInput")) {
        var size = CGSize.zero
        if let raw = attribute(element, kAXSizeAttribute) { AXValueGetValue(raw as! AXValue, .cgSize, &size) }
        print(["role": role, "identifier": identifier, "title": title, "description": description, "width": String(Double(size.width))])
        if title == "编辑…" || description == "编辑…" { editButtons.append(element) }
        if (title == "添加" || description == "添加") && size.width < 50 { addButtons.append(element) }
    }
    if role == kAXStaticTextRole {
        let value = attribute(element, kAXValueAttribute) as? String ?? ""
        for label in [title, description, value] where ["搜狗离线精简", "搜狗拼音", "简体中文", "英语", "输入法", "文字输入"].contains(label) {
            print("label", label)
            if (CommandLine.arguments.contains("english") && label == "英语") || (CommandLine.arguments.contains("chinese") && label == "简体中文") {
                var parent = attribute(element, kAXParentAttribute) as! AXUIElement?
                for _ in 0..<5 {
                    guard let node = parent else { break }
                    if attribute(node, kAXRoleAttribute) as? String == kAXRowRole { languageRows.append(node); break }
                    parent = attribute(node, kAXParentAttribute) as! AXUIElement?
                }
            }
        }
    }
    for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { visit(child, depth + 1) }
}
visit(root, 0)
if CommandLine.arguments.contains("edit-dialog"), let first = editButtons.first {
    print("open-edit-dialog", AXUIElementPerformAction(first, kAXPressAction as CFString).rawValue)
}
if CommandLine.arguments.contains("add-dialog"), addButtons.count == 1 {
    print("open-add-dialog", AXUIElementPerformAction(addButtons[0], kAXPressAction as CFString).rawValue)
}
if languageRows.count == 1 {
    print("select-language", AXUIElementSetAttributeValue(languageRows[0], kAXSelectedAttribute as CFString, kCFBooleanTrue).rawValue)
}
