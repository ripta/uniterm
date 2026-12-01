(import uniterm)

# Three sends to one pane, each of which the test settles on its own.
(uniterm/send "p:1" "a.txt" "first")
(uniterm/send "p:1" "b.txt" "second")
(uniterm/send "p:1" "c.txt" "third")
