(import uniterm)

# Pane 6 closes as soon as it takes its file. The next call finds it gone.
(uniterm/send "p:6" "gone.txt" "first")
(uniterm/send "p:1" "kept.txt" "second")
