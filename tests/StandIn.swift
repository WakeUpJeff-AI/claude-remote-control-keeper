// A stand-in for the Claude app, for tests/standin-check.sh: an app with no
// window that runs until it is told to quit. In test mode RC Keeper watches
// this app's bundle identifier instead of Claude's.
//
// It is a regular app with a Dock icon, as Claude is: macOS announces launches
// only for those, not for menu bar or background apps.
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.run()
