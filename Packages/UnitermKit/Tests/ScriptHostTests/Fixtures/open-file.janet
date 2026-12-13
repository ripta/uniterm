(import uniterm)

(def made (uniterm/open-file "/synthetic/project"))

(assert (= (made :outcome) "opened") "the open says it opened")
(assert (= (made :new-pane) true) "a pane the open made says so")
(assert (= (made :pane-id) "p:99@7") "the new pane names itself")

(def tab (uniterm/open-file "/synthetic/notes.txt" :pane "p:1"))

(assert (= (tab :outcome) "opened") "the tab open says it opened")
(assert (nil? (tab :new-pane)) "a tab in a named pane is no new pane")
(assert (= (tab :pane-id) "p:1@7") "the tab names the pane it was named")
(assert (= (tab :tab-id) "t:6") "the tab has its own identity")
