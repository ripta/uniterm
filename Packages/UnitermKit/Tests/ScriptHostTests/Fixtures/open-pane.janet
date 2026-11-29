(import uniterm)

(def made (uniterm/open-pane :terminal "p:1"))

(assert (= (made :window-id) "w:7") "the new pane names its window")
(assert (= (made :pane-id) "p:99@7") "the new pane has its own identity")
(assert (= (made :tab-id) "t:100") "the new pane names its first tab")

(uniterm/open-pane :data-viewer "p:1" :axis :column :directory "/synthetic/work")
(uniterm/open-pane :browser "p:1" :axis :row :directory nil)
(uniterm/open-pane :map-viewer "p:2" :control :remote-controlled)
(uniterm/open-pane :text-viewer "p:1" :control :disconnected)
