(import uniterm)

(def filled (uniterm/send "p:1" "report.csv" "a,b\n1,2\n"))

(assert (= (filled :pane-id) "p:1@7") "a send names the pane it filled")
(assert (= (filled :tab-id) "t:1") "a send names the tab it filled")

(uniterm/send "p:1" "notes.txt" @"buffer content")
(uniterm/send "p:1" "empty.txt" "")
