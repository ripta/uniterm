(import uniterm)

(def panes (uniterm/list-panes "w:7"))

(assert (= (length panes) 2) "the window has two panes")

(def first-pane (panes 0))

(assert (= (first-pane :pane-id) "p:1") "the pane identity arrives")
(assert (= (first-pane :window-id) "w:7") "the window identity arrives")
(assert (= (first-pane :applet) "terminal") "the applet type arrives")
(assert (= (first-pane :held-directory) "/synthetic/work") "the held directory arrives")
(assert (= (first-pane :owner) "user") "the owner arrives")
(assert (first-pane :focused) "the first pane is focused")
(assert (= (length (first-pane :tabs)) 2) "the pane has two tabs")
(assert (= (((first-pane :tabs) 1) :tab-id) "t:2") "the tab identity arrives")
(assert (= ((panes 1) :owner) "me") "a pane the program made is its own")
(assert (nil? ((panes 1) :held-directory)) "a pane that reports no directory has none")

# The identity of a window from a listing is as good as the one a program was given.
(assert (= (length (uniterm/list-panes (first-pane :window-id))) 2) "a listed window names itself")

# A window that is not open answers nil.
(assert (nil? (uniterm/list-panes "w:8")) "a closed window has no panes")
