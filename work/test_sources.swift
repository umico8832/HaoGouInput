import Carbon
import Foundation

let arguments=Array(CommandLine.arguments.dropFirst())
let disable=arguments.first == "disable"
let requested=Set(arguments.dropFirst())
let current=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
func property(_ source:TISInputSource,_ key:CFString)->String {
    guard let pointer=TISGetInputSourceProperty(source,key) else {return ""}
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
}
let active=current.map{property($0,kTISPropertyInputSourceID)} ?? ""
let all=TISCreateInputSourceList(nil,true)?.takeRetainedValue() as? [TISInputSource] ?? []
var rows=[[String:Any]]()
for source in all {
    let id=property(source,kTISPropertyInputSourceID)
    guard id.range(of:"^dev\\.ht[0-9]{3}t\\.inputmethod(\\.test)?\\.pinyin$",options:.regularExpression) != nil else {continue}
    if !requested.isEmpty && !requested.contains(id) {continue}
    var row:[String:Any]=["source_id":id,"selected":id == active]
    if disable && requested.contains(id) {
        row["disable_status"]=id == active ? -1 : TISDisableInputSource(source)
    }
    rows.append(row)
}
print(String(data:try JSONSerialization.data(withJSONObject:["current_source":active,"test_sources":rows]),encoding:.utf8)!)
