(import uniterm)

(def tabs (uniterm/find-tabs {:applet :browser :owner :me :order :nearest}))

(assert (= (length tabs) 1) "one tab is found")
(assert (= ((tabs 0) :tab-id) "t:3") "the tab identity arrives")
(assert (= ((tabs 0) :pane-id) "p:2") "the tab names its pane")
(assert (= ((tabs 0) :owner) "me") "the owner arrives")

(def panes (uniterm/find-panes {:title "Page" :order :last}))

(assert (= ((panes 0) :pane-id) "p:2") "the pane identity arrives")
(assert (nil? ((panes 0) :tab-id)) "a pane result names no tab")
(assert (= (length (uniterm/find-tabs)) 1) "a query is optional")
(assert (= (length (uniterm/find-tabs @{})) 1) "a table is a query too")

(uniterm/find-tabs {:owner :other})
(uniterm/find-panes {:owner :user :order :first})
