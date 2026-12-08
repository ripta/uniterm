(print "before")
(defn f [] (ev/sleep 0.2) (print "after"))
(f)
(print "end")
