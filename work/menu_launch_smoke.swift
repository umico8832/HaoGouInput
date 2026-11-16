import AppKit
import ApplicationServices
import Foundation
import Carbon
func value(_ e:AXUIElement,_ key:String)->Any? {var v:CFTypeRef?;return AXUIElementCopyAttributeValue(e,key as CFString,&v) == .success ? v:nil}
let action=CommandLine.arguments[1]
guard ["preflight","page","close","menu","settings","statistics"].contains(action) else {exit(2)}
guard CommandLine.arguments.count>2 else {exit(2)}
let identifier=CommandLine.arguments[2]
guard identifier.hasPrefix("dev.ht") else {exit(2)}
if action == "preflight" {
 let builtin = NSScreen.screens.contains { screen in
  (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? false
 }
 print(String(data:try JSONSerialization.data(withJSONObject:["accessibility":AXIsProcessTrusted(),"builtin_display":builtin]),encoding:.utf8)!)
 exit(0)
}
func windows()->[AXUIElement] {
 guard let app=NSRunningApplication.runningApplications(withBundleIdentifier:identifier).first else {return []}
 return value(AXUIElementCreateApplication(app.processIdentifier),kAXWindowsAttribute) as? [AXUIElement] ?? []
}
if action=="page" {
 let w=windows()
 let report:[String:Any]=["windows":w.count,"title":w.count == 1 ? value(w[0],kAXTitleAttribute) as? String ?? "none" : "none"]
 print(String(data:try JSONSerialization.data(withJSONObject:report),encoding:.utf8)!)
 exit(0)
}
if action=="close" {
 let w=windows();guard w.count==1,let raw=value(w[0],kAXCloseButtonAttribute) else {exit(4)}
 print(AXUIElementPerformAction(raw as! AXUIElement,kAXPressAction as CFString).rawValue);exit(0)
}
let apps=["com.apple.TextInputMenuAgent","com.apple.systemuiserver","com.apple.controlcenter"].flatMap{NSRunningApplication.runningApplications(withBundleIdentifier:$0)}
guard CommandLine.arguments.count>3 else {exit(2)}
let sourceID=CommandLine.arguments[3]
guard sourceID.hasPrefix(identifier.replacingOccurrences(of:".preferences",with:".inputmethod")),sourceID.hasSuffix(".pinyin") else {exit(2)}
guard let source=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
      let rawID=TISGetInputSourceProperty(source,kTISPropertyInputSourceID),
      Unmanaged<CFString>.fromOpaque(rawID).takeUnretainedValue() as String==sourceID,
      let rawName=TISGetInputSourceProperty(source,kTISPropertyLocalizedName) else {exit(4)}
let sourceName=Unmanaged<CFString>.fromOpaque(rawName).takeUnretainedValue() as String
var extras=[AXUIElement](),visited=Set<CFHashCode>()
func find(_ e:AXUIElement,_ depth:Int) {
 guard depth<12,visited.insert(CFHash(e)).inserted else {return}
 if value(e,kAXRoleAttribute) as? String==kAXMenuBarItemRole {
  let label=(value(e,kAXDescriptionAttribute) as? String ?? "")+(value(e,kAXTitleAttribute) as? String ?? "")
  if label.contains("好狗开发测试") || label.contains("好狗输入法") || label.isEmpty {extras.append(e)}
  return
 }
 for c in value(e,kAXChildrenAttribute) as? [AXUIElement] ?? [] {find(c,depth+1)}
 for key in [kAXMenuBarAttribute,"AXExtrasMenuBar"] {if let raw=value(e,key) {find(raw as! AXUIElement,depth+1)}}
}
for app in apps {find(AXUIElementCreateApplication(app.processIdentifier),0)}
guard extras.count==1 else {exit(4)}
if action=="menu" {print(AXUIElementPerformAction(extras[0],kAXPressAction as CFString).rawValue);exit(0)}
let expected=action=="statistics" ? "字数统计…":"设置…"
var items=[AXUIElement]()
var checkedSource=false
func findItem(_ e:AXUIElement,_ depth:Int) {
 guard depth<8 else {return}
 if value(e,kAXRoleAttribute) as? String==kAXMenuItemRole && value(e,kAXTitleAttribute) as? String==expected {items.append(e)}
 if value(e,kAXRoleAttribute) as? String==kAXMenuItemRole && value(e,kAXTitleAttribute) as? String==sourceName {
  checkedSource = !(value(e,"AXMenuItemMarkChar") as? String ?? "").isEmpty
 }
 for c in value(e,kAXChildrenAttribute) as? [AXUIElement] ?? [] {findItem(c,depth+1)}
}
findItem(extras[0],0)
guard items.count==1 && checkedSource else {exit(4)}
print(AXUIElementPerformAction(items[0],kAXPressAction as CFString).rawValue)
