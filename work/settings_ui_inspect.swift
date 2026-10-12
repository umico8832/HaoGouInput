import AppKit
import ApplicationServices
import Foundation

let identifier=CommandLine.arguments.count>1 ? CommandLine.arguments[1] : "dev.sgtry.SogouPreference"
guard ["dev.sgtry.SogouPreference","dev.sgoff.SGOffPreference"].contains(identifier),
      let app=NSRunningApplication.runningApplications(withBundleIdentifier:identifier).first else { exit(3) }
func attribute(_ element:AXUIElement,_ key:String)->Any? {
    var result:CFTypeRef?
    guard AXUIElementCopyAttributeValue(element,key as CFString,&result) == .success else { return nil }
    return result
}
var visited=Set<CFHashCode>()
var matched=[AXUIElement]()
let press=CommandLine.arguments.count>2 ? CommandLine.arguments[2] : nil
func visit(_ element:AXUIElement,_ depth:Int) {
    guard depth<24, visited.count<16000, visited.insert(CFHash(element)).inserted else { return }
    let role=attribute(element,kAXRoleAttribute) as? String ?? ""
    let title=attribute(element,kAXTitleAttribute) as? String ?? ""
    let description=attribute(element,kAXDescriptionAttribute) as? String ?? ""
    let value=attribute(element,kAXValueAttribute) as? String ?? ""
    if [kAXButtonRole,kAXCheckBoxRole,kAXRadioButtonRole,kAXPopUpButtonRole,kAXStaticTextRole,kAXTextFieldRole].contains(role) {
        let label=title.isEmpty ? description : title
        if !label.isEmpty || !value.isEmpty {
            let hideCount=identifier=="dev.sgoff.SGOffPreference" && role==kAXStaticTextRole && (!value.isEmpty && value.allSatisfy { $0.isNumber || $0=="," })
            print(role,label,hideCount ? "<local count>" : value)
        }
        if let press=press, label==press, [kAXButtonRole,kAXCheckBoxRole,kAXRadioButtonRole].contains(role) { matched.append(element) }
    }
    for child in attribute(element,kAXChildrenAttribute) as? [AXUIElement] ?? [] { visit(child,depth+1) }
}
let root=AXUIElementCreateApplication(app.processIdentifier)
visit(root,0)
if press != nil {
    guard matched.count==1 else { print("press target is not unique",matched.count);exit(4) }
    print("pressed",AXUIElementPerformAction(matched[0],kAXPressAction as CFString).rawValue)
}
let windows=CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []
for w in windows where w[kCGWindowOwnerPID as String] as? Int == Int(app.processIdentifier) {
    print("OWN_WINDOW",w[kCGWindowNumber as String] ?? "",w[kCGWindowBounds as String] ?? "")
}
