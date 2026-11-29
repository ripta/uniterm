(import uniterm)

(defn refuses [label needle f]
  (def [ok message] (protect (f)))
  (assert (not ok) (string label " was accepted"))
  (assert (string/find needle (string message)) (string label " failed with: " message)))

(def pane "p:1")

(refuses "no argument" "arity" (fn [] (uniterm/open-tab)))
(refuses "a number" "identity string" (fn [] (uniterm/open-tab 3)))
(refuses "nil" "identity string" (fn [] (uniterm/open-tab nil)))
(refuses "an old pane reference" "no longer names a place" (fn [] (uniterm/open-tab {:window 7 :pane 1})))
(refuses "an old nearest target" "no longer names a place" (fn [] (uniterm/open-tab {:nearest :browser})))
(refuses "an old own-window struct" "no longer names a place" (fn [] (uniterm/open-tab {:own-window true})))
(refuses "an unknown alias" "only aliases" (fn [] (uniterm/open-tab :nearest)))
(refuses "an empty identity" "must not be empty" (fn [] (uniterm/open-tab "")))
(refuses "a long identity" "most is" (fn [] (uniterm/open-tab (string/repeat "p" 65))))
(refuses "a relative directory" "absolute path" (fn [] (uniterm/open-tab pane :directory "../up")))
(refuses "an option with no value" "needs a value" (fn [] (uniterm/open-tab pane :directory)))
(refuses "an axis" "only option" (fn [] (uniterm/open-tab pane :axis :row)))
(refuses "a repeated directory" "twice" (fn [] (uniterm/open-tab pane :directory "/a" :directory "/b")))
