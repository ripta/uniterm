# A presenter for a Markdown deck. It shows one slide at a time in a text viewer pane beside the
# terminal that runs it.
#
# Usage: uniterm run presenter.janet deck.md (turn on remote control for this terminal first)
#
# Before you run it, enable remote control on this terminal with File, Enable Remote Control. The
# presenter opens the slide pane from this terminal, and uniterm refuses to lay out beside a
# terminal that is disconnected. Once the first slide shows, you may disconnect the terminal again.
#
# The slide pane takes focus when it opens. Right, Down, Page Down, and Space step forward. Left,
# Up, and Page Up step back. Each step is also a command in the palette, and so is Stop
# Presentation, which has no key. Ctrl-C in this terminal ends the presentation too.
#
# The deck is one Markdown file. A line of exactly `---` ends a slide when a blank line comes before
# it, or it starts the deck. It never ends one when it sits right under a line of text, inside a
# code fence, inside a <pre>, <script>, <style>, or <textarea> block, or inside an HTML comment or
# another block that runs past blank lines. Two separators in a row make no blank slide. A deck
# that starts with front matter shows it as text.
#
# A link or image reference definition anywhere in the deck applies to every slide. A slide that
# names a label gets the deck's definition of it, unless the slide defines it too. A slide that
# holds nothing but definitions is not shown, so a deck may keep them in a slide of their own.
#
# Images load only from inside the deck's folder. A path that leaves the folder with .., an
# absolute path, a remote address, and a protected place inside the folder show their alt text.
# The text viewer shows the same alt text for an image that is missing.
#
# The presenter checks the whole deck before it opens a pane. It refuses a slide over the text
# viewer's size limit, a control character other than tab and line breaks, and an empty deck.

# The :id is optional. A file that is signed needs one, and Trust This Identity remembers the
# approval under it, so a later signed version that asks for nothing new runs with no sheet.
(declare-permissions {:id "dev.example.presenter" :name "Presenter"}
  {:kind :pane-control}
  {:kind :input-file}
  {:kind :controller-commands
   :commands [{:name :next-slide
               :title "Next Slide"
               :keys [:right :down :page-down :space]}
              {:name :previous-slide
               :title "Previous Slide"
               :keys [:left :up :page-up]}
              {:name :stop-presentation
               :title "Stop Presentation"}]})

(import uniterm)

# The most bytes of Markdown the text viewer takes in one slide, definitions included. At this
# size every slide fits the script helper's JSON limit, even when each byte needs two to write.
(def- max-slide-bytes 12288)

# A read for a command waits this long at most, so Ctrl-C ends the presenter within a second.
(def- poll-millis 1000)

# Consecutive failed reads that end the presenter, and how long to wait after each one. The wait
# spreads five failures over a couple of seconds, so a burst of instant failures cannot end a talk
# before the app recovers.
(def- max-read-failures 5)
(def- failure-pause 0.5)

# Waits through a hook that a test can replace, so no test sleeps for real.
(defn- pause [seconds]
  ((dyn :presenter-pause os/sleep) seconds))

(def- viewer-schema [0 0])

(def- control-set
  ~(+ (range "\x00\x08") "\x0b" "\x0c" (range "\x0e\x1f") "\x7f"))

(def- first-control (peg/compile ~(* (any (if-not ,control-set 1)) (<- ,control-set))))

(def- blank-line (peg/compile ~(* (any (set " \t")) -1)))
(def- separator-line (peg/compile ~(* "---" (any (set " \t")) -1)))
(def- heading-line
  (peg/compile ~(* (between 0 3 " ") (between 1 6 "#") (+ (set " \t") -1))))
(def- code-indent (peg/compile ~(+ (at-least 4 " ") (* (between 0 3 " ") "\t"))))

# A fence opens with three or more backticks or tildes. A backtick fence takes no backtick in its
# info string. The match is [kind size].
(def- fence-open
  (peg/compile
    ~{:main (* (between 0 3 " ") (+ :tick :tilde))
      :tick (* (/ (<- (at-least 3 "`")) ,|[:tick (length $)]) (any (if-not "`" 1)) -1)
      :tilde (* (/ (<- (at-least 3 "~")) ,|[:tilde (length $)]) (any 1) -1)}))

(def- tick-close
  (peg/compile
    ~(* (between 0 3 " ") (/ (<- (at-least 3 "`")) ,length) (any (set " \t")) -1)))

(def- tilde-close
  (peg/compile
    ~(* (between 0 3 " ") (/ (<- (at-least 3 "~")) ,length) (any (set " \t")) -1)))

# The HTML blocks that run past a blank line, as CommonMark starts them. Every other HTML block
# ends at the blank line the separator rule needs anyway. The patterns read a lowercased line.
(def- html-starts
  [[:raw (peg/compile ~(* (between 0 3 " ") "<" (+ "pre" "script" "style" "textarea")
                          (+ (set " \t>") -1)))]
   [:comment (peg/compile ~(* (between 0 3 " ") "<!--"))]
   [:instruction (peg/compile ~(* (between 0 3 " ") "<?"))]
   [:cdata (peg/compile ~(* (between 0 3 " ") "<![cdata["))]
   [:declaration (peg/compile ~(* (between 0 3 " ") "<!" (range "az")))]])

(def- html-ends
  {:raw ["</pre>" "</script>" "</style>" "</textarea>"]
   :comment ["-->"]
   :instruction ["?>"]
   :cdata ["]]>"]
   :declaration [">"]})

# A reference definition on one line: [label]: destination "optional title".
(def- reference-definition
  (peg/compile
    ~{:main (* (between 0 3 " ") "[" (<- :label) "]:" :gap (+ :angle :bare)
               (? (* :gap :title)) (any (set " \t")) -1)
      :label (some (+ (* "\\" 1) (if-not (set "[]") 1)))
      :gap (some (set " \t"))
      :angle (* "<" (any (+ (* "\\" 1) (if-not (set "<>") 1))) ">")
      :bare (some (if-not (+ (set " \t") (range "\x00\x1f")) 1))
      :title (+ (* "\"" (any (+ (* "\\" 1) (if-not "\"" 1))) "\"")
                (* "'" (any (+ (* "\\" 1) (if-not "'" 1))) "'")
                (* "(" (any (+ (* "\\" 1) (if-not (set "()") 1))) ")"))}))

(def- bracketed
  (peg/compile ~(any (+ (* "[" (<- (any (if-not (set "[]") 1))) "]") 1))))

(def- whitespace-run (peg/compile ~(some (set " \t\r\n"))))

# Text for a terminal or the status bar. A control byte shows as \xNN, a C1 control character as
# \u00NN, and a limit cuts the text on a character boundary.
(defn- visible [text &opt limit]
  (def size (length text))
  (def out @"")
  (var index 0)
  (var cut false)

  (while (and (< index size) (not cut))
    (def byte (text index))
    (def lead (cond (< byte 0xc0) 1 (< byte 0xe0) 2 (< byte 0xf0) 3 4))
    (def width (min lead (- size index)))
    (def following (if (< (+ index 1) size) (text (+ index 1)) 0))
    (def piece
      (cond
        (or (< byte 0x20) (= byte 0x7f)) (string/format "\\x%02x" byte)
        (and (= byte 0xc2) (<= 0x80 following 0x9f)) (string/format "\\u%04x" following)
        (string/slice text index (+ index width))))

    (if (and limit (> (+ (length out) (length piece)) limit))
      (set cut true)
      (do
        (buffer/push out piece)
        (+= index width))))

  (if cut (string out "...") (string out)))

(defn- status [level text]
  (protect (uniterm/post-status level (visible text 1500))))

# Prints the details to the terminal and posts them to the status bar, then ends the run with the
# summary. The error text of a run is short, so the lines carry what the user needs to fix.
(defn- fail [summary &opt details]
  (def lines (or details []))

  (each line lines (eprint "  - " (visible line)))
  (eflush)
  (status :error (string summary (if (empty? lines) "" (string ": " (string/join lines " ")))))
  (error summary))

(defn- warn [text]
  (eprint "warning: " (visible text))
  (eflush)
  (status :warning text))

(defn- kind-of [reason]
  (and (struct? reason) (get reason :kind)))

(defn- interrupted? [reason]
  (= (kind-of reason) :interrupted))

(defn- describe [reason]
  (if (struct? reason)
    (visible (string (get reason :kind "failed") ": " (get reason :message "no message")) 300)
    (visible (string reason) 300)))

(defn- blank? [line]
  (not (nil? (peg/match blank-line line))))

(defn- fold [text]
  (string/ascii-lower (string/trim (peg/replace-all whitespace-run " " text))))

(defn- deck-lines [text]
  (string/split "\n" (string/replace-all "\r" "\n" (string/replace-all "\r\n" "\n" text))))

(defn- html-kind [line]
  (def low (string/ascii-lower line))

  (get (find |(peg/match ($ 1) low) html-starts) 0))

(defn- ends-html? [kind line]
  (def low (string/ascii-lower line))

  (not (nil? (find |(string/find $ low) (html-ends kind)))))

(defn- closes-fence? [line fence]
  (def size (get (peg/match (if (= (fence :char) :tick) tick-close tilde-close) line) 0))

  (and size (>= size (fence :size))))

(defn- always-sent? [label]
  (or (not (nil? (find |(>= $ 0x80) label))) (not (nil? (string/find "\\" label)))))

# One pass over the lines. It finds the separators and the reference definitions, and it tracks the
# fence or HTML block each line may sit in. Its open block is what the deck leaves unclosed.
(defn- scan-deck [lines]
  (def separators @[])
  (def definitions @[])
  (var block nil)
  (var previous :start)

  (for index 0 (length lines)
    (def line (lines index))

    (if block
      (when (if (= (block :type) :fence)
              (closes-fence? line block)
              (ends-html? (block :kind) line))
        (set block nil)
        (set previous :close))

      (do
        (def fence (get (peg/match fence-open line) 0))
        (def html (html-kind line))
        (def found (when (not= previous :text) (peg/match reference-definition line)))
        (def label (get found 0))

        (cond
          (blank? line)
          (set previous :blank)

          (and (peg/match separator-line line) (find |(= previous $) [:start :blank :separator]))
          (do
            (array/push separators index)
            (set previous :separator))

          fence
          (do
            (set block {:type :fence :char (fence 0) :size (fence 1) :line index})
            (set previous :in))

          html
          (if (ends-html? html line)
            (set previous :close)
            (do
              (set block {:type :html :kind html :line index})
              (set previous :in)))

          (and label (< (length label) 1000) (not (blank? label)))
          (do
            (array/push definitions
                        {:index index :label (fold label) :always (always-sent? label) :line line})
            (set previous :definition))

          (peg/match heading-line line)
          (set previous :heading)

          (and (not= previous :text) (peg/match code-indent line))
          (set previous :code)

          (set previous :text)))))

  {:separators separators :definitions definitions :open block})

# The first and last line of each slide that holds more than whitespace and reference
# definitions. A slide of definitions alone would show as a blank slide, and the definitions still
# reach the slides that name them.
(defn- slide-ranges [lines separators definitions]
  (def ranges @[])
  (def definition-lines @{})

  (each definition definitions (put definition-lines (definition :index) true))
  (def bounds [-1 ;separators (length lines)])

  (for at 0 (- (length bounds) 1)
    (var top (+ (bounds at) 1))
    (var bottom (- (bounds (+ at 1)) 1))

    (while (and (<= top bottom) (blank? (lines top))) (++ top))
    (while (and (<= top bottom) (blank? (lines bottom))) (-- bottom))

    (when (and (<= top bottom)
               (find |(not (or (blank? (lines $)) (definition-lines $))) (range top (+ bottom 1))))
      (array/push ranges [top bottom])))

  ranges)

(defn- mentioned-labels [text]
  (def names @{})

  (each name (peg/match bracketed text) (put names (fold name) true))

  names)

# Every slide, with the text the presenter sends for it. The text ends with the deck's definitions
# that the slide may name, after a blank line. A slide that leaves a block open gets none, since a
# blank line would not end the block.
(defn- build-slides [lines scan]
  (def ranges (slide-ranges lines (scan :separators) (scan :definitions)))
  (def total (length ranges))
  (def owned (seq [_ :range [0 total]] @{}))
  (def distinct @[])
  (def seen @{})
  (var at 0)

  (each definition (scan :definitions)
    (while (and (< at total) (> (definition :index) (get-in ranges [at 1]))) (++ at))

    (when (and (< at total) (>= (definition :index) (get-in ranges [at 0])))
      (put (owned at) (definition :label) true))

    (unless (seen (definition :label))
      (put seen (definition :label) true)
      (array/push distinct definition)))

  (def slides @[])

  (for at 0 total
    (def [top bottom] (ranges at))
    (def text (string/join (array/slice lines top (+ bottom 1)) "\n"))
    (def open? (and (scan :open) (= at (- total 1))))
    (def names (mentioned-labels text))
    (def wanted
      (if open?
        []
        (filter |(and (not ((owned at) ($ :label)))
                      (or ($ :always) (names ($ :label))))
                distinct)))
    (def addition
      (if (empty? wanted) "" (string "\n\n" (string/join (map |($ :line) wanted) "\n"))))

    (array/push slides {:number (+ at 1)
                        :top (+ top 1)
                        :bottom (+ bottom 1)
                        :text (string text addition)
                        :own-bytes (length text)
                        :extra-bytes (length addition)}))

  slides)

(defn- describe-open [block]
  (if (= (block :type) :fence)
    (string "the code fence opened at line " (+ (block :line) 1) " is never closed")
    (string "the HTML block opened at line " (+ (block :line) 1) " is never closed")))

# Reads the whole deck and returns {:slides :problems :warnings}. A problem stops the run before
# any pane opens, and a warning does not.
(defn- check-deck [text]
  (def lines (deck-lines text))
  (def problems @[])
  (def warnings @[])
  (var controls 0)

  (for index 0 (length lines)
    (def found (peg/match first-control (lines index)))

    (when found
      (++ controls)

      (when (<= controls 10)
        (array/push problems
                    (string "line " (+ index 1) " holds the control character " (visible (found 0))
                            ". Only a tab and a line break may appear in a deck.")))))

  (when (> controls 10)
    (array/push problems (string (- controls 10) " more lines hold control characters")))

  (def scan (scan-deck lines))
  (def slides (build-slides lines scan))
  (def open (scan :open))

  (when open
    (array/push warnings
                (string (describe-open open) ", so the rest of the deck is one slide")))

  (var oversized false)

  (each slide slides
    (def bytes (+ (slide :own-bytes) (slide :extra-bytes)))

    (when (> bytes max-slide-bytes)
      (set oversized true)
      (array/push problems
                  (string "slide " (slide :number) " (lines " (slide :top) " to " (slide :bottom)
                          ") is " bytes " bytes, over the limit of " max-slide-bytes
                          ". The slide is " (slide :own-bytes) " bytes, and its definitions add "
                          (slide :extra-bytes) " bytes."))))

  (when (and oversized open)
    (array/push problems
                (string (describe-open open) ". The last slide runs to the end of the deck, "
                        "which is the likely cause.")))

  (when (empty? slides)
    (array/push problems
                (string "the deck is empty, or holds only separators, definitions, and whitespace. "
                        "There is nothing to present.")))

  {:slides slides :problems problems :warnings warnings})

(def- enable-step
  (string "this terminal is not remote-controlled, so the presenter cannot open a slide pane "
          "beside it. Enable remote control on it with File, Enable Remote Control, then run the "
          "presenter again. You may disconnect it once the first slide shows"))

(defn- own-window []
  (get (uniterm/list-windows) 0))

(defn- disconnected? [window]
  (= (string (get window :control "")) "disconnected"))

# Reads the mode again, never the text of a refusal, to tell a disconnected terminal from any other
# reason a layout is refused.
(defn- disconnected-now? []
  (def [ok window] (protect (own-window)))

  (and ok window (disconnected? window)))

(defn- layout-beside [source weight]
  {:split :row
   :children [{:pane-id source}
              {:open :text-viewer :control :remote-controlled :weight weight}]})

# Opens the slide pane to the right of the terminal at two thirds, or at equal weight when two
# thirds does not fit. It returns the slide pane's identity.
(defn- open-slide-pane [source]
  (def reasons @[])
  (var viewer nil)

  (each weight [2 1]
    (unless viewer
      (def [ok result] (protect (uniterm/request-layout source (layout-beside source weight))))

      (cond
        ok
        (set viewer ((get (result :panes) 1) :pane-id))

        (interrupted? result)
        (error result)

        (do
          (array/push reasons (describe result))

          (when (disconnected-now?) (fail enable-step))))))

  (unless viewer
    (fail "the slide pane does not fit beside this terminal"
          [(string "Widen this terminal's pane, or close a stale slide pane from an earlier run, "
                   "then run the presenter again.")
           (string "uniterm said, at two thirds: " (get reasons 0))
           (string "uniterm said, at equal weight: " (get reasons 1))]))

  viewer)

(defn- show [viewer slide folder]
  (uniterm/send-command viewer :text-viewer viewer-schema :show-markdown
                        {:text (slide :text) :style "slide" :base-folder folder}))

(defn- step-loop [reader viewer slides folder]
  (var index 0)
  (var failures 0)
  (var running true)

  (defn go [target]
    (cond
      (< target 0)
      (status :info "This is the first slide.")

      (>= target (length slides))
      (status :info "This is the last slide.")

      (let [[ok result] (protect (show viewer (slides target) folder))]
        (if ok
          (set index target)
          (do
            (when (interrupted? result) (error result))
            (status :error (string "Slide " (+ target 1) " did not show: " (describe result))))))))

  (while running
    (def [ok event] (protect (uniterm/next-command reader poll-millis)))

    (cond
      ok
      (do
        (set failures 0)

        (when event
          (def [handled result]
            (protect
              (case (event :name)
                :next-slide (go (+ index 1))
                :previous-slide (go (- index 1))
                :stop-presentation (set running false))))

          (unless handled
            (when (interrupted? result) (error result))
            (status :error (string "The presenter hit an error: " (describe result))))))

      (= (kind-of event) :ended)
      (set running false)

      (interrupted? event)
      (error event)

      (= (kind-of event) :dropped)
      (status :warning
              "Some key presses were dropped. Step again if the slide is not the one you want.")

      (do
        (++ failures)
        (status :error (string "The presenter could not read commands: " (describe event)))

        (when (>= failures max-read-failures)
          (error "the presenter stopped after repeated failures to read commands"))

        (pause failure-pause)))))

(defn- present []
  (def deck (check-deck (uniterm/input-text)))
  (def slides (deck :slides))
  (def problems (deck :problems))
  (def me (own-window))

  (unless (and me (me :pane-id))
    (fail "the presenter must run in a uniterm terminal pane" problems))

  (when (disconnected? me) (fail enable-step problems))

  (unless (empty? problems) (fail "the deck cannot be presented" problems))

  (each warning (deck :warnings) (warn warning))

  (def folder (uniterm/input-folder))
  (def reader (uniterm/command-events))
  (def viewer (open-slide-pane (me :pane-id)))
  (def [shown reason] (protect (show viewer (first slides) folder)))

  (unless shown
    (when (interrupted? reason) (error reason))
    (fail "the first slide did not show" [(describe reason)]))

  (print "Presenting " (length slides) (if (= (length slides) 1) " slide" " slides")
         " in the pane to the right of this terminal.")
  (print "Next Slide: Right, Down, Page Down, or Space. Previous Slide: Left, Up, or Page Up.")
  (print "Both are in the command palette, which also has Stop Presentation.")
  (print "To end the presentation, run Stop Presentation, or press Ctrl-C in this terminal.")
  (print "You may disconnect this terminal now. Stepping, Stop, and images keep working.")
  (flush)

  (step-loop reader viewer slides folder)

  (print "The presentation ended. The pane keeps the last slide.")
  (flush))

(present)
