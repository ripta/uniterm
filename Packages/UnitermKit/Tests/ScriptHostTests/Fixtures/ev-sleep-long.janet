(import uniterm)

# Tells the app it is waiting, then waits far longer than any test. A fiber it spawned would print
# if the run outlived the interrupt, and so would the form after it.
(uniterm/post-status :info "waiting")

(do
  (ev/spawn (ev/sleep 1) (print "spawned ran"))
  (ev/sleep 30))

(print "next form ran")
