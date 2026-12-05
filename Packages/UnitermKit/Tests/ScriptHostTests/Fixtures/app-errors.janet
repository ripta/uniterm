(import uniterm)

(defn refuses [label needle f]
  (def [ok message] (protect (f)))
  (assert (not ok) (string label " was accepted"))
  (assert (string/find needle (string message)) (string label " failed with: " message)))

(defn fails-as [label kind f]
  (def [ok failure] (protect (f)))
  (assert (not ok) (string label " was accepted"))
  (assert (= (type failure) :struct) (string label " raised text, not a struct: " failure))
  (assert (= (failure :kind) kind) (string label " failed as " (failure :kind)))
  (assert (string? (failure :message)) (string label " carried no message")))

(def pane "p:1")
(def gone "p:404")
(def busy "p:403")

(fails-as "an unknown kind" :bad-argument (fn [] (uniterm/open-pane :bogus pane)))
(fails-as "a closed pane" :not-found (fn [] (uniterm/open-pane :terminal gone)))
(fails-as "a pane with no room" :refused (fn [] (uniterm/open-pane :terminal busy)))
(fails-as "a tab in a closed pane" :not-found (fn [] (uniterm/open-tab gone)))
(fails-as "a tab in a pane that has none" :refused (fn [] (uniterm/open-tab busy)))
(refuses "a send to a closed pane" "No place with that identity" (fn [] (uniterm/send gone "a.txt" "x")))
(refuses "a send to a terminal" "owns this pane's input" (fn [] (uniterm/send busy "a.txt" "x")))

# The script survives every refusal, and the app still answers.
(assert (= (length (uniterm/list-windows)) 2) "the app still answers")
