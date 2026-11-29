(import uniterm)

(def tab (uniterm/open-tab "p:1"))

(assert (= (tab :window-id) "w:7") "the tab names its window")
(assert (= (tab :pane-id) "p:1@7") "the tab names its pane")
(assert (= (tab :tab-id) "t:5") "the tab has its own identity")

(uniterm/open-tab "p:1" :directory "/synthetic/tab")
