(import uniterm)

# A call past its budget raises a struct of :rate-limited, on every call the budget can refuse
# that the fake window layer can answer by pane. The window layer's own tests cover the rest.
(def limited "p:405")

(defn fails-rate-limited [label f]
  (def [ok failure] (protect (f)))
  (assert (not ok) (string label " was accepted"))
  (assert (struct? failure) (string label " raised text: " failure))
  (assert (= (failure :kind) :rate-limited) (string label " failed as " (failure :kind)))
  (assert (string/find "refills over time" (failure :message)) (string label ": " (failure :message))))

(fails-rate-limited "send-command" (fn [] (uniterm/send-command limited :fixture-slides 0 :status)))
(fails-rate-limited "open-pane" (fn [] (uniterm/open-pane :terminal limited)))
(fails-rate-limited "open-tab" (fn [] (uniterm/open-tab limited)))

(fails-rate-limited "request-layout"
  (fn [] (uniterm/request-layout limited {:split :row :children [{:pane-id limited}]})))
(fails-rate-limited "ask"
  (fn [] (uniterm/ask {:items [{:id :ok :text "Sure?" :type :boolean}]})))

(print "done")
