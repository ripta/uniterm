(import uniterm)

# Waits under a deadline far longer than any test. The deadline's timer stays queued unless the
# interrupt ends it with the form.
(uniterm/post-status :info "waiting")

(ev/with-deadline 30 (ev/sleep 30))

(print "next form ran")
