(import uniterm)

(def made (uniterm/open-pane :terminal :own-window :control :remote-controlled))

(assert (= (made :pane-id) "p:99@7") "the new pane has its own identity")
