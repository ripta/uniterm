(import uniterm)

(defn refuses [label needle f]
  (def [ok message] (protect (f)))
  (assert (not ok) (string label " was accepted"))
  (assert (string/find needle (string message)) (string label " failed with: " message)))

(refuses "too many arguments" "arity" (fn [] (uniterm/find-tabs {} {})))
(refuses "a string query" "struct or a table" (fn [] (uniterm/find-tabs "browser")))
(refuses "an unknown key" "query keys" (fn [] (uniterm/find-tabs {:sort :nearest})))
(refuses "a string applet" "keyword" (fn [] (uniterm/find-tabs {:applet "browser"})))
(refuses "a long applet" "most is" (fn [] (uniterm/find-tabs {:applet (keyword (string/repeat "k" 33))})))
(refuses "a bad owner" ":me, :other, or :user" (fn [] (uniterm/find-tabs {:owner :nobody})))
(refuses "a keyword title" "must be a string" (fn [] (uniterm/find-panes {:title :docs})))
(refuses "an empty title" "empty" (fn [] (uniterm/find-panes {:title ""})))
(refuses "a bad order" ":first, :last, or :nearest" (fn [] (uniterm/find-panes {:order :closest})))
(refuses "the retired mine" "Write :owner :me" (fn [] (uniterm/find-tabs {:mine true})))
(refuses "the retired nearest" "Write :order :nearest" (fn [] (uniterm/find-tabs {:nearest true})))
(refuses "the retired last" "Write :order :last" (fn [] (uniterm/find-tabs {:last true})))
