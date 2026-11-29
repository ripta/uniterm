(import uniterm/browser)

(def reader (browser/events "p:1" "t:3"))

(print "ready")
(flush)
(browser/wait-for reader "navigation-finished" 60000)
(print "after")
