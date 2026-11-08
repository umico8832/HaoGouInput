import Foundation

@main
enum GuardLaunchTests {
    static func main() throws {
        var checks:[String:Bool]=[:]
        checks["sandboxed_argumentless_launch_waits_for_request"] = try GuardLaunchCommand(arguments:["guard"]) == .awaitRequest
        checks["explicit_background_launch_is_headless"] = try GuardLaunchCommand(arguments:["guard","--run"]) == .run
        checks["explicit_settings_launch_supported"] = try GuardLaunchCommand(arguments:["guard","--settings"]) == .settings
        checks["test_root_argument_supported"] = try GuardLaunchCommand(arguments:["guard","--settings-test","fixture"]) == .testSettings("fixture")
        for (index,args) in [[],["guard","unknown"],["guard","--run","extra"],["guard","--settings-test"]].enumerated() {
            do {_ = try GuardLaunchCommand(arguments:args);checks["invalid_\(index)_rejected"]=false}
            catch {checks["invalid_\(index)_rejected"]=true}
        }
        precondition(checks.values.allSatisfy{$0})
        print(String(data:try JSONSerialization.data(withJSONObject:["passed":true,"checks":checks],options:.sortedKeys),encoding:.utf8)!)
    }
}
