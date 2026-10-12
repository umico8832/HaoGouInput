import AppKit
import ApplicationServices
import Foundation

guard let app=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.systempreferences").first else { exit(3) }
func attribute(_ element:AXUIElement,_ key:String)->Any? {
    var value:CFTypeRef?
    guard AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success else { return nil }
    return value
}
var visited=Set<CFHashCode>()
var rows=[AXUIElement]()
var add=[AXUIElement]()
var done=[AXUIElement]()
var labels=Set<String>()
func visit(_ element:AXUIElement,_ depth:Int) {
    guard depth<28,visited.count<16000,visited.insert(CFHash(element)).inserted else { return }
    let role=attribute(element,kAXRoleAttribute) as? String ?? ""
    let texts=[kAXTitleAttribute,kAXDescriptionAttribute,kAXValueAttribute].compactMap {attribute(element,$0) as? String}
    for text in texts where text.contains("好狗") || text.contains("HaoGou") { labels.insert(text) }
    if role==kAXStaticTextRole && texts.contains(where:{["好狗输入法","HaoGouInput"].contains($0)}) {
        var parent=attribute(element,kAXParentAttribute) as! AXUIElement?
        for _ in 0..<6 {
            guard let node=parent else { break }
            if attribute(node,kAXRoleAttribute) as? String==kAXRowRole { rows.append(node);break }
            parent=attribute(node,kAXParentAttribute) as! AXUIElement?
        }
    }
    if role==kAXButtonRole {
        var size=CGSize.zero
        if let raw=attribute(element,kAXSizeAttribute) { AXValueGetValue(raw as! AXValue,.cgSize,&size) }
        if texts.contains("添加") && size.width>50 && attribute(element,kAXEnabledAttribute) as? Bool==true { add.append(element) }
        if texts.contains("完成") && attribute(element,kAXEnabledAttribute) as? Bool==true { done.append(element) }
    }
    for child in attribute(element,kAXChildrenAttribute) as? [AXUIElement] ?? [] { visit(child,depth+1) }
}
visit(AXUIElementCreateApplication(app.processIdentifier),0)
print("matching_labels",labels.sorted(),"matching_rows",rows.count,"enabled_add_buttons",add.count,"done_buttons",done.count)
if CommandLine.arguments.contains("select") {
    guard rows.count==1 else { exit(4) }
    print("select",AXUIElementSetAttributeValue(rows[0],kAXSelectedAttribute as CFString,kCFBooleanTrue).rawValue)
}
if CommandLine.arguments.contains("add") {
    guard add.count==1 else { exit(4) }
    print("add",AXUIElementPerformAction(add[0],kAXPressAction as CFString).rawValue)
}
if CommandLine.arguments.contains("done") {
    guard done.count==1 else { exit(4) }
    print("done",AXUIElementPerformAction(done[0],kAXPressAction as CFString).rawValue)
}
