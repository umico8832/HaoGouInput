import Foundation

enum GuardLaunchCommand: Equatable {
    case awaitRequest, run, settings, testSettings(String)

    init(arguments: [String]) throws {
        if arguments.count == 1 { self = .awaitRequest }
        else if arguments.count == 2, arguments[1] == "--run" { self = .run }
        else if arguments.count == 2, arguments[1] == "--settings" { self = .settings }
        else if arguments.count == 3, arguments[1] == "--settings-test" { self = .testSettings(arguments[2]) }
        else { throw GuardError.invalidSession }
    }
}
