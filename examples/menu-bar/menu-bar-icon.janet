# Puts a red hammer in the macOS menu bar and keeps it there for ten minutes.
#
# Run it from a uniterm tab at the root of the repository:
#
#   uniterm run examples/menu-bar/menu-bar-icon.janet
#
# The first run asks for approval in Window > Pending Requests. Choose Allow for This Run. Press
# Control-C in the tab to end the script, which takes the icon down.

(declare-permissions {:id "dev.uniterm.example.menu-bar-icon" :name "Menu Bar Icon Example"}
  {:kind :menu-bar})

(import uniterm)

(uniterm/set-menu-bar-icon {:symbol "hammer.fill" :tint :red})
(print "The icon is up. Press Control-C to take it down.")
(flush)

# A single long sleep cannot be interrupted, since the system retries it after a signal. Short
# sleeps let one Control-C reach the VM within a second.
(for _ 0 600 (os/sleep 1))
