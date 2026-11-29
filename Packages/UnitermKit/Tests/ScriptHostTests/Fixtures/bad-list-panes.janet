(import uniterm)

(defn refuses [label needle f]
  (def [ok message] (protect (f)))
  (assert (not ok) (string label " was accepted"))
  (assert (string/find needle (string message)) (string label " failed with: " message)))

(refuses "no argument" "arity" (fn [] (uniterm/list-panes)))
(refuses "two arguments" "arity" (fn [] (uniterm/list-panes "w:1" 2)))
(refuses "a number" "identity string" (fn [] (uniterm/list-panes 7)))
(refuses "nil" "identity string" (fn [] (uniterm/list-panes nil)))
(refuses "a keyword" "identity string" (fn [] (uniterm/list-panes :window)))
(refuses "an old window struct" "no longer names a place" (fn [] (uniterm/list-panes {:window 7})))
(refuses "an empty struct" "no longer names a place" (fn [] (uniterm/list-panes {})))
(refuses "an empty identity" "must not be empty" (fn [] (uniterm/list-panes "")))
(refuses "a long identity" "most is" (fn [] (uniterm/list-panes (string/repeat "w" 65))))
(refuses "list-windows takes nothing" "arity" (fn [] (uniterm/list-windows 1)))
