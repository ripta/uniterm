(import uniterm)

(defn wait-then-fail [] (ev/sleep 0.1) (error "failed after the wait"))

(wait-then-fail)
(print "not reached")
