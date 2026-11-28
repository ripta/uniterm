(import uniterm)

(def [ok message] (protect (uniterm/open-pane :terminal {:own-window true} :control :remote-controlled)))

(assert (not ok) "a script in a tab opened beside its own window")
(assert (string/find "own-window target" (string message)) (string "refused with: " message))
