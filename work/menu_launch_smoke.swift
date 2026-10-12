import AppKit
import ApplicationServices
import Foundation
func value(_ e:AXUIElement,_ key:String)->Any? {var v:CFTypeRef?;return AXUIElementCopyAttributeValue(e,key as CFString,&v) == .success ? v:nil}
let action=CommandLine.arguments[1]
guard ["page","close","menu","settings","statistics"].contains(action) else {exit(2)}
let identifier=CommandLine.arguments.count>2 ? CommandLine.arguments[2]:"dev.sgoff.SGOffPreference"
func windows()->[AXUIElement] {
 guard let app=NSRunningApplication.runningApplications(withBundleIdentifier:identifier).first else {return []}
 return value(AXUIElementCreateApplication(app.processIdentifier),kAXWindowsAttribute) as? [AXUIElement] ?? []
}
if action=="page" {
 let w=windows();var stats=false,common=false
 func inspect(_ e:AXUIElement,_ depth:Int) {
  guard depth<20 else {return}
  if value(e,kAXRoleAttribute) as? String==kAXStaticTextRole {
   let label=value(e,kAXValueAttribute) as? String ?? ""
   stats = stats || label=="本地字数统计"
   common = common || label=="默认状态"
  }
  for c in value(e,kAXChildrenAttribute) as? [AXUIElement] ?? [] {inspect(c,depth+1)}
 }
 for e in w {inspect(e,0)}
 let report:[String:Any]=["windows":w.count,"page":stats ? "statistics":common ? "settings":"none"]
 print(String(data:try JSONSerialization.data(withJSONObject:report),encoding:.utf8)!)
 exit(0)
}
if action=="close" {
 let w=windows();guard w.count==1,let raw=value(w[0],kAXCloseButtonAttribute) else {exit(4)}
 print(AXUIElementPerformAction(raw as! AXUIElement,kAXPressAction as CFString).rawValue);exit(0)
}
let apps=["com.apple.TextInputMenuAgent","com.apple.systemuiserver","com.apple.controlcenter"].flatMap{NSRunningApplication.runningApplications(withBundleIdentifier:$0)}
var extras=[AXUIElement](),visited=Set<CFHashCode>()
func find(_ e:AXUIElement,_ depth:Int) {
 guard depth<12,visited.insert(CFHash(e)).inserted else {return}
 if value(e,kAXRoleAttribute) as? String==kAXMenuBarItemRole {
  let label=(value(e,kAXDescriptionAttribute) as? String ?? "")+(value(e,kAXTitleAttribute) as? String ?? "")
  if label.contains("搜狗离线精简") || label.contains("好狗输入法") || label.isEmpty {extras.append(e)}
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
func findItem(_ e:AXUIElement,_ depth:Int) {
 guard depth<8 else {return}
 if value(e,kAXRoleAttribute) as? String==kAXMenuItemRole && value(e,kAXTitleAttribute) as? String==expected {items.append(e)}
 for c in value(e,kAXChildrenAttribute) as? [AXUIElement] ?? [] {findItem(c,depth+1)}
}
findItem(extras[0],0)
guard items.count==1 else {exit(4)}
print(AXUIElementPerformAction(items[0],kAXPressAction as CFString).rawValue)
