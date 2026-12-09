(import uniterm)

# Two files go to tab 1 and then tab 2 of one pane. A third goes to tab 2 again.
(uniterm/send "t:1@7" "a.txt" "first")
(uniterm/send "t:2@7" "b.txt" "second")
(uniterm/send "t:2@7" "c.txt" "third")
