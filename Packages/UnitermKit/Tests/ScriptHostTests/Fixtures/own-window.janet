(import uniterm)

(def [ok failure] (protect (uniterm/open-pane :terminal :own-window :control :remote-controlled)))

(assert (not ok) "a script in a tab opened beside its own window")
(assert (= (failure :kind) :refused) (string "refused as " (failure :kind)))
(assert (string/find "own-window target" (failure :message)) (string "refused with: " (failure :message)))
