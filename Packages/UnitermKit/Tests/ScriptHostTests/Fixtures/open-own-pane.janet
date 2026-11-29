(import uniterm)

(def made (uniterm/open-pane :terminal {:own-window true} :control :remote-controlled))

(assert (= (made :pane) 99) "the new pane has its own ID")
