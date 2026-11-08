"""Deploy through the single installation updater; user data stays in place."""

import subprocess
import app_update


def swift(code):
    return subprocess.check_output(["xcrun", "swift", "-e", code], text=True).strip()


def current_source():
    return swift('import Carbon; if let s=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let p=TISGetInputSourceProperty(s,kTISPropertyInputSourceID) { print(Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue()) }')


def select_source(identifier):
    code='import Carbon; import Foundation; let id=CommandLine.arguments[1]; let f=[kTISPropertyInputSourceID as String:id] as CFDictionary; guard let a=TISCreateInputSourceList(f,false)?.takeRetainedValue() as? [TISInputSource], let s=a.first else { exit(3) }; exit(TISSelectInputSource(s)==0 ? 0 : 4)'
    subprocess.run(["xcrun", "swift", "-e", code, identifier], check=True)


if __name__ == "__main__":
    app_update.main()
