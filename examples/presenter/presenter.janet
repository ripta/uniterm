# A presenter for a Markdown deck, a PDF, or a folder of images. It shows one slide at a time in a
# text viewer pane beside the terminal that runs it. With exactly two separate displays it moves
# that window to the audience display and shows tagged speaker notes on the primary display.
#
# Usage: uniterm run presenter.janet <deck.md | talk.pdf | folder/>
# Run it in a uniterm terminal pane. Turn on remote control for this terminal first.
#
# The input kind follows its name. A file whose name ends in .pdf shows one slide per page, titled
# by the page's outline entry when the PDF has one. A folder shows one slide per image, in natural
# name order, with each name as the alt text. Any other file is a Markdown deck, described below.
#
# Before you run it, enable remote control on this terminal with File, Enable Remote Control. The
# presenter opens the slide pane from this terminal, and uniterm refuses to lay out beside a
# terminal that is disconnected. Once the first slide shows, you may disconnect the terminal again.
#
# The slide pane takes focus when it opens. Right, Down, Page Down, and Space step forward. Left,
# Up, and Page Up step back. Each step is also a command in the palette, and so is Stop
# Presentation, which has no key. Ctrl-C in this terminal ends the presentation too.
#
# Type a slide number and press Return to jump to it. The status bar shows the number as you type.
# Escape clears it, and so does a step key or a few seconds of quiet. A number out of range leaves
# the slide in place and says the range. Home shows the first slide and End the last.
#
# Go to Slide in the palette shows an index of slide numbers and titles. A slide's title is its
# first heading, and a slide with none lists by number. Up and Down move the highlight. Left, Right,
# Page Up, Page Down, and Space turn the page. Return jumps to the highlighted slide, and Escape
# closes the index. With a notes window open, the index and the typed number show there, where the
# audience does not see them. Without one, the index shows in the slide pane. On a layout whose
# digit row needs Shift, such as AZERTY, numbers typed on the digit row do not reach the presenter.
# Digits on a numeric keypad need no Shift and do reach it. Without a keypad, the index is the way
# to jump.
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
# A block comment starting with <!-- notes: holds speaker notes. Close it with --> and put no
# text after the closer on that line. Put multiple notes on a slide in separate comments.
#
# If the slide pane closes or moves out of its window, the presentation ends with one message.
# If the notes pane does, the presenter says so once and the slides keep stepping. If this
# terminal moves out of its window with Pop Out Pane, uniterm revokes the run and the presenter
# ends.
#
# A folder deck lists png, jpg, jpeg, gif, webp, heic, tif, tiff, and bmp files. It skips names that
# start with a dot, links that leave the folder, and anything that is not a regular file.
#
# The limits are 5000 pages, 5000 images, 50000 folder entries looked at, 240 bytes of an outline
# title, and 60000 bytes of outline in all. An outline may nest 32 levels and hold 20000 entries.
# Past a limit the run ends with a message that names it, before any pane opens. A title is cut at
# its limit. A name tree past 20000 pairs leaves the later names unresolved, so their pages list by
# number.
#
# The presenter checks the whole deck before it opens a pane. It refuses a slide or its notes over
# the text viewer's size limit, a control character other than tab and line breaks, and an empty deck.

# The :id is optional. A file that is signed needs one, and Trust This Identity remembers the
# approval under it, so a later signed version that asks for nothing new runs with no sheet.
(declare-permissions {:id "dev.example.presenter" :name "Presenter"}
  {:kind :pane-control}
  {:kind :pane-zoom}
  {:kind :window-open}
  {:kind :window-placement}
  {:kind :input-file}
  {:kind :controller-commands
   :commands [{:name :next-slide
               :title "Next Slide"
               :keys [:right :down :page-down :space]}
              {:name :previous-slide
               :title "Previous Slide"
               :keys [:left :up :page-up]}
              {:name :stop-presentation
               :title "Stop Presentation"}
              {:name :zoom-slide :title "Zoom Slide" :keys [:z]}
              {:name :go-to-slide
               :title "Go to Slide"
               :keys [:0 :1 :2 :3 :4 :5 :6 :7 :8 :9]}
              {:name :jump-to-typed-slide :title "Jump to Typed Slide" :keys [:return]}
              {:name :clear-typed-slide :title "Clear Typed Slide" :keys [:escape]}
              {:name :first-slide :title "First Slide" :keys [:home]}
              {:name :last-slide :title "Last Slide" :keys [:end]}]})

(import uniterm)

# The most bytes of Markdown the text viewer takes in one slide, definitions included. At this
# size every slide fits the script helper's JSON limit, even when each byte needs two to write.
(def- max-slide-bytes 12288)
(def- max-notes-bytes max-slide-bytes)

# A read for a command waits this long at most, so Ctrl-C ends the presenter within a second.
(def- poll-millis 1000)

# A typed slide number clears after this many seconds without a digit, so a stale number never
# fires on a later Return. The interval is its own, apart from the read timeout above. A read that
# times out still checks it, so it ends within one read of passing.
(def- typed-clear-seconds 5)

# The most digits a typed number holds. More digits are ignored.
(def- max-typed-digits 6)

# The slides the index lists on one page.
#
# The viewer shrinks type down to a floor of 15 pixels, and a line of the index takes about 25
# pixels there. A page also holds two short paragraphs and a list's margins.
#
# So a page fits with no scrolling in a pane of at least 800 by 500 pixels. A smaller pane may
# scroll, and each page names the highlighted entry at its top so it stays in view.
(def- index-page-size 12)

# A title is cut to this many characters before it is escaped, so an entry fits one line in the
# pane above.
(def- index-title-chars 60)

# The clock a test can replace, so no test waits for real. It returns seconds.
(defn- clock []
  ((dyn :presenter-clock os/clock)))

# Consecutive failed reads that end the presenter, and how long to wait after each one. The wait
# spreads five failures over a couple of seconds, so a burst of instant failures cannot end a talk
# before the app recovers.
(def- max-read-failures 5)
(def- failure-pause 0.5)

# Waits through a hook that a test can replace, so no test sleeps for real.
(defn- pause [seconds]
  ((dyn :presenter-pause os/sleep) seconds))

(def- viewer-schema [0 0])

# What a slide's notes comment becomes in the text sent to the slide. The viewer drops a block that
# holds exactly this comment before it lays the slide out, so notes between two lines of a
# paragraph or two list items leave the slide as it was. It is a distinctive comment, so a deck's
# own empty comment, such as the one that splits two lists, stays in the slide.
(def- notes-placeholder "<!--um-notes-->")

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

(def- comment-open
  (peg/compile ~(* (between 0 3 " ") "<!--" (<- (any 1)))))

(def- notes-tag
  (peg/compile ~(* (any (set " \t"))
                   (set "nN") (set "oO") (set "tT") (set "eE") (set "sS") ":"
                   (<- (any 1)))))

(defn- closes-fence? [line fence]
  (def size (get (peg/match (if (= (fence :char) :tick) tick-close tilde-close) line) 0))

  (and size (>= size (fence :size))))

(defn- always-sent? [label]
  (or (not (nil? (find |(>= $ 0x80) label))) (not (nil? (string/find "\\" label)))))

(defn- escaped-byte? [text at]
  (var before (- at 1))
  (while (and (>= before 0) (= (get text before) 92)) (-- before))
  (= 1 (% (- at before 1) 2)))

# Finds an HTML comment delimiter outside inline code in one Markdown paragraph. A backtick
# run without a matching run is literal text and protects no delimiter.
(defn- note-delimiter [text]
  (var at 0)
  (var found nil)

  (while (and (not found) (< at (length text)))
    (def close (string/find "-->" text at))
    (def open (string/find "<!--" text at))
    (def tick (string/find "`" text at))
    (def mark (cond (nil? close) open (nil? open) close (min open close)))

    (cond
      (nil? mark)
      (set at (length text))

      (or (nil? tick) (< mark tick))
      (set found [(if (= mark open) :open :close) mark])

      (escaped-byte? text tick)
      (set at (+ tick 1))

      (do
        (var end (+ tick 1))
        (while (= (get text end) 96) (++ end))
        (def size (- end tick))
        (var next (string/find "`" text end))
        (var matched false)

        (while (and next (not matched))
          (var after (+ next 1))
          (while (= (get text after) 96) (++ after))
          (if (= (- after next) size)
            (do (set matched true) (set end after))
            (set next (string/find "`" text after))))

        (set at end))))

  found)

(defn- check-note-tail [prose first problems]
  (def text (string/join prose "\n"))
  (def [kind byte] (or (note-delimiter text) [nil 0]))

  (when (= kind :close)
    (def offset (- (length (string/split "\n" (string/slice text 0 byte))) 1))
    (array/push problems [(+ first offset) "an extra --> follows a speaker notes comment"]))

  (not= kind :open))

(defn- finish-notes [notes problems block line index close]
  (array/push (block :body) (string/slice line 0 close))
  (array/push notes {:first (block :line) :last index
                     :text (string/trim (string/join (block :body) "\n"))})

  (unless (blank? (string/slice line (+ close 3)))
    (array/push problems [index "text follows the closing --> of a speaker notes comment"])))

# One pass over the lines. It finds the separators and the reference definitions, and it tracks the
# fence or HTML block each line may sit in. Its open block is what the deck leaves unclosed.
(defn- scan-deck [lines]
  (def separators @[])
  (def definitions @[])
  (def notes @[])
  (def problems @[])
  (var comments false)
  (var after-notes false)
  (var prose @[])
  (var prose-first 0)
  (var block nil)
  (var previous :start)

  (for index 0 (length lines)
    (def line (lines index))

    (if block
      (let [tag (when (block :comment-head) (get (peg/match notes-tag line) 0))
            note (if tag {:type :notes :line (block :line) :body @[]} block)
            body (or tag line)]
        (if (= (note :type) :notes)
          (let [close (string/find "-->" body)]
            (if close
              (do
                (finish-notes notes problems note body index close)
                (set block nil)
                (set after-notes true)
                (set previous :close))
              (do
                (array/push (note :body) body)
                (set block note))))
          (if (if (= (block :type) :fence)
                (closes-fence? line block)
                (ends-html? (block :kind) line))
            (do
              (set block nil)
              (set previous :close))
            (when (and (block :comment-head) (not (blank? line)))
              (set block {:type :html :kind :comment :line (block :line)})))))

      (do
        (def fence (get (peg/match fence-open line) 0))
        (def html (html-kind line))
        (def comment (get (peg/match comment-open line) 0))
        (def tagged (when comment (get (peg/match notes-tag comment) 0)))

        (def separator
          (and (peg/match separator-line line) (find |(= previous $) [:start :blank :separator])))
        (def indented (and (not= previous :text) (peg/match code-indent line)))
        (def heading (peg/match heading-line line))
        (def boundary (or fence html separator indented (blank? line) heading))

        (when (and boundary (not (empty? prose)))
          (set after-notes (check-note-tail prose prose-first problems))
          (set prose @[]))

        (when (= html :comment)
          (set comments true)
          (set after-notes false))

        (when after-notes
          (cond
            heading
            (set after-notes (check-note-tail [line] index problems))

            (not boundary)
            (do
              (when (empty? prose) (set prose-first index))
              (array/push prose line))))

        (def found (when (not= previous :text) (peg/match reference-definition line)))
        (def label (get found 0))

        (cond
          (blank? line)
          (set previous :blank)

          separator
          (do
            (array/push separators index)
            (set previous :separator)
            (set after-notes false))

          fence
          (do
            (set block {:type :fence :char (fence 0) :size (fence 1) :line index})
            (set previous :in))

          tagged
          (let [note {:type :notes :line index :body @[]}
                close (string/find "-->" tagged)]
            (if close
              (do
                (finish-notes notes problems note tagged index close)
                (set after-notes true)
                (set previous :close))
              (do
                (array/push (note :body) tagged)
                (set block note)
                (set previous :in))))

          html
          (if (ends-html? html line)
            (set previous :close)
            (do
              (set block {:type :html :kind html :line index
                          :comment-head (and comment (blank? comment))})
              (set previous :in)))

          (and label (< (length label) 1000) (not (blank? label)))
          (do
            (array/push definitions
                        {:index index :label (fold label) :always (always-sent? label) :line line})
            (set previous :definition))

          heading
          (set previous :heading)

          indented
          (set previous :code)

          (set previous :text)))))

  (unless (empty? prose) (check-note-tail prose prose-first problems))

  (when (and block (= (block :type) :notes))
    (array/push problems [(block :line) "a speaker notes comment is never closed"]))

  {:separators separators :definitions definitions :open block :notes notes
   :problems problems :comments comments})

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

(def- heading-text
  (peg/compile ~(* (between 0 3 " ") (between 1 6 "#") (some (set " \t")) (<- (any 1)))))

(def- heading-close
  (peg/compile ~(* (<- (to (* (some (set " \t")) (some "#") (any (set " \t")) -1)))
                   (some (set " \t")) (some "#") (any (set " \t")) -1)))

# The text of a slide's first heading, as the deck wrote it, or nil. A line inside a code fence, or
# inside an HTML block that runs past blank lines, is raw text and no heading. The text is untrusted
# Markdown, so the index escapes it before it shows.
(defn- heading-title [text]
  (var block nil)
  (var found nil)

  (each line (deck-lines text)
    (unless found
      (cond
        (and block (= (block :type) :fence))
        (when (closes-fence? line block) (set block nil))

        block
        (when (ends-html? (block :kind) line) (set block nil))

        (if-let [opened (get (peg/match fence-open line) 0)]
          (set block {:type :fence :char (opened 0) :size (opened 1)})
          (if-let [kind (html-kind line)]
            (unless (ends-html? kind line) (set block {:type :html :kind kind}))
            (when-let [heading (peg/match heading-text line)]
              (def trimmed (string/trim (heading 0)))
              (def closed (peg/match heading-close trimmed))
              (def title (string/trim (if closed (closed 0) trimmed)))

              (unless (empty? title) (set found title))))))))

  found)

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
  (def preview (array/slice lines 0))
  (var note-at 0)

  (each note (scan :notes)
    (put preview (note :first) notes-placeholder)
    (for line (+ (note :first) 1) (+ (note :last) 1)
      (put preview line nil)))

  (for at 0 total
    (def [top bottom] (ranges at))
    (def text (string/join (filter |(not (nil? $)) (array/slice preview top (+ bottom 1))) "\n"))
    (def speaker @[])

    (while (and (< note-at (length (scan :notes)))
                (<= ((get (scan :notes) note-at) :first) bottom))
      (def note (get (scan :notes) note-at))
      (when (>= (note :first) top) (array/push speaker (note :text)))
      (++ note-at))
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
                        :title (heading-title text)
                        :notes (string/join speaker "\n\n")
                        :tagged (not (empty? speaker))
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

  (each [line reason] (scan :problems)
    (def slide (find |(<= ($ :top) (+ line 1) ($ :bottom)) slides))
    (array/push problems
                (string "slide " (get slide :number 1) ", line " (+ line 1) ": " reason)))

  (var oversized false)

  (each slide slides
    (def bytes (+ (slide :own-bytes) (slide :extra-bytes)))
    (def note-bytes (length (slide :notes)))

    (when (> note-bytes max-notes-bytes)
      (array/push problems
                  (string "slide " (slide :number) " has " note-bytes
                          " bytes of speaker notes, over the limit of " max-notes-bytes ".")))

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

  {:slides slides :problems problems :warnings warnings :comments (scan :comments)})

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
# thirds does not fit. It returns the slide pane's identity and the identity of its tab. A command to
# the viewer names the tab, and zooming names the pane.
(defn- open-slide-pane [source]
  (def reasons @[])
  (var viewer nil)

  (each weight [2 1]
    (unless viewer
      (def [ok result] (protect (uniterm/request-layout source (layout-beside source weight))))

      (cond
        ok
        (let [placed (get (result :panes) 1)]
          (set viewer {:pane (placed :pane-id) :tab (placed :tab-id)}))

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

# Controls, including the C1 range, and every kind of white space become one space, so a title is
# one line.
(def- title-gap
  (peg/compile ~(some (+ (set " \t\r\n\x0b\x0c") (range "\x00\x1f") "\x7f"
                         (* "\xc2" (range "\x80\x9f"))))))

# The first characters of a text, cut on a character boundary.
(defn- cut-characters [text limit]
  (def size (length text))
  (var index 0)
  (var count 0)

  (while (and (< index size) (< count limit))
    (def byte (text index))
    (def lead (cond (< byte 0xc0) 1 (< byte 0xe0) 2 (< byte 0xf0) 3 4))

    (+= index (min lead (- size index)))
    (++ count))

  (string/slice text 0 index))

# A backslash before any ASCII punctuation character makes it plain text in Markdown, so a title
# that holds an image reference, a link, a tag, or an entity shows as the characters it holds.
(defn- escape-markdown [text]
  (def out @"")

  (each byte text
    (when (or (<= 0x21 byte 0x2f) (<= 0x3a byte 0x40) (<= 0x5b byte 0x60) (<= 0x7b byte 0x7e))
      (buffer/push-byte out 92))

    (buffer/push-byte out byte))

  (string out))

# A slide's title as one line of Markdown text, or nil when it has none.
(defn- index-title [slide]
  (when-let [raw (slide :title)]
    (def flat (string/trim (peg/replace-all title-gap " " raw)))

    (unless (empty? flat)
      (def head (cut-characters flat index-title-chars))

      (string (escape-markdown head) (if (< (length head) (length flat)) "..." "")))))

(defn- index-label [slide]
  (def title (index-title slide))

  (if title (string (slide :number) ": " title) (string (slide :number))))

(defn- index-pages [slides]
  (div (+ (length slides) index-page-size -1) index-page-size))

# The Markdown of the index page that holds the highlighted slide: a header, a line naming the
# highlighted entry, one list line per slide, and a footer of keys.
#
# The highlighted entry is marked in the list and named above it, so it stays in view in a pane too
# small for the whole page. A non-empty `typed` replaces the naming line with the typed number.
(defn- index-markdown [slides highlight typed]
  (def page (div highlight index-page-size))
  (def first-entry (* page index-page-size))
  (def last-entry (min (length slides) (+ first-entry index-page-size)))
  (def entries @[])

  (for at first-entry last-entry
    (def label (index-label (slides at)))

    (array/push entries (if (= at highlight) (string "- **\xe2\x96\xb6 " label "**") (string "- " label))))

  (def jump
    (if (empty? typed)
      (string "Return jumps to **" (index-label (slides highlight)) "**.")
      (string "You typed **" typed "**. Return jumps to slide " typed ".")))

  (string "**Go to slide.** Page " (+ page 1) " of " (index-pages slides) ".\n\n"
          jump "\n\n"
          (string/join entries "\n") "\n\n"
          "Up and Down move. Left and Right turn the page. Escape closes."))

(defn- typed-markdown [typed total]
  (string "**Go to slide:** " typed " of " total "\n\nReturn jumps. Escape clears."))

# A slide goes to the tab the presenter made. The viewer's show-markdown never selects the tab it
# names, so a tab the user adds beside the slides neither takes a slide nor is replaced by one.
(defn- show-text [viewer text folder]
  (uniterm/send-command (viewer :tab) :text-viewer viewer-schema :show-markdown
                        {:text text :style "slide" :base-folder folder}))

(defn- show [viewer slide folder]
  (show-text viewer (slide :text) folder))

# Shows text in a viewer's tab. The tab's identity is the target.
(defn- show-plain [tab text]
  (uniterm/send-command tab :text-viewer viewer-schema :show-markdown {:text text}))

(defn- show-notes [viewer slide]
  (show-plain viewer (slide :notes)))

(defn- zoom-slide [viewer]
  (def unzoomed (uniterm/unzoom-pane (viewer :pane)))

  (unless (= (get unzoomed :outcome) "unzoomed")
    (def zoomed (uniterm/zoom-pane (viewer :pane)))

    (case (get zoomed :outcome)
      "already-zoomed"
      (status :info "Use Zoom Pane in the zoomed pane to end its zoom, then use Zoom Slide.")
      "not-a-member"
      (status :warning "The slide pane is no longer controlled by the presenter."))))

(defn- display-message [outcome]
  (case outcome
    "mirrored-displays" "Displays are mirrored. Speaker notes need two separate displays."
    "one-display" "Only one display is in use. Connect the projector and rerun to see speaker notes."
    "no-audience-display" "No audience display was selected. Use exactly two separate displays."
    "shared-spaces" "Displays share Spaces, so the slide window fills the display without entering full screen."
    nil))

(defn- setup-displays [tagged]
  (def [placed reply] (protect (uniterm/place-window)))

  (unless placed
    (when (interrupted? reply) (error reply))
    (warn (string "The source window could not be placed: " (describe reply))))

  (def outcome (get reply :outcome))

  (when (or tagged (= outcome "shared-spaces"))
    (when-let [message (display-message outcome)] (print message)))

  (when (and tagged (find |(= outcome $) ["full-screen" "shared-spaces"]))
    (def [opened result]
      (protect (uniterm/open-window {:open :text-viewer :control :remote-controlled})))

    (if opened
      (if-let [pane (get (get result :panes) 0)]
        (pane :tab-id)
        (when-let [message (display-message (get result :outcome))] (print message)))
      (do
        (when (interrupted? result) (error result))
        (warn (string "The notes window could not open: " (describe result)))))))

# A pane that popped out of its window, or closed, has an identity that names nothing, and a send to
# it fails as not found. Each message says so once, since the identity never names a pane again.
(def- slide-pane-left
  (string "The slide pane closed or left this window, so the presentation ended. "
          "Run the presenter again to show the slides."))

(def- notes-pane-left
  (string "The notes pane closed or left its window, so speaker notes are no longer shown. "
          "The slides keep stepping."))

(defn- digit-of [input]
  (def text (string input))

  (when (and (= (length text) 1) (<= 48 (text 0) 57)) text))

(defn- number-of [digits]
  (var number 0)

  (each byte digits (set number (+ (* number 10) (- byte 48))))

  number)

(defn- step-loop [reader viewer slides folder notes]
  (def total (length slides))
  (var notes-viewer notes)
  (var index 0)
  (var failures 0)
  (var running true)
  (var typed "")
  (var typed-at 0)
  (var now 0)
  (var listing false)
  (var highlight 0)

  # A failed send to the slide pane ends the run when the pane is gone. Any other failure is told
  # and the pane keeps what it showed. It returns whether the text showed.
  (defn draw-slide-pane [text label]
    (def [ok result] (protect (show-text viewer text folder)))

    (unless ok
      (when (interrupted? result) (error result))

      (if (= (kind-of result) :not-found)
        (do
          (set running false)
          (warn slide-pane-left))
        (status :error (string label " did not show: " (describe result)))))

    ok)

  (defn draw-notes [text]
    (when notes-viewer
      (def [sent reason] (protect (show-plain notes-viewer text)))

      (unless sent
        (when (interrupted? reason) (error reason))

        (if (= (kind-of reason) :not-found)
          (do
            (set notes-viewer nil)

            (if listing
              (do
                (set listing false)
                (set typed "")
                (warn (string notes-pane-left " The index closed with it.")))
              (warn notes-pane-left)))
          (warn (string "Speaker notes did not show: " (describe reason)))))))

  # What the notes window holds: the index, else the typed number, else the slide's notes.
  (defn refresh-notes []
    (draw-notes
      (cond
        listing (index-markdown slides highlight typed)
        (not (empty? typed)) (typed-markdown typed total)
        ((slides index) :notes))))

  # Draws the index or the current slide where the index belongs. With a notes window that is the
  # notes window, which the audience does not see. Without one it is the slide pane.
  (defn refresh-index []
    (if notes-viewer
      (refresh-notes)
      (if listing
        (draw-slide-pane (index-markdown slides highlight "") "The slide index")
        (draw-slide-pane ((slides index) :text) (string "Slide " (+ index 1))))))

  (defn go [target]
    (cond
      (< target 0)
      (do (status :info "This is the first slide.") false)

      (>= target total)
      (do (status :info "This is the last slide.") false)

      (if (draw-slide-pane ((slides target) :text) (string "Slide " (+ target 1)))
        (do
          (set index target)
          (when notes-viewer (draw-notes ((slides target) :notes)))
          true)
        false)))

  (defn clear-typed []
    (unless (empty? typed)
      (set typed "")
      (status :info "Slide number cleared.")
      (when notes-viewer (refresh-notes))))

  (defn expire-typed []
    (when (and (not (empty? typed)) (> (- now typed-at) typed-clear-seconds))
      (clear-typed)))

  (defn type-digit [digit]
    (when (< (length typed) max-typed-digits)
      (set typed (string typed digit)))

    (set typed-at now)
    (status :info (string "Go to slide: " typed " of " total ". Return jumps. Escape clears."))
    (when notes-viewer (refresh-notes)))

  (defn open-index []
    (clear-typed)
    (set listing true)
    (set highlight index)
    (refresh-index))

  (defn close-index []
    (clear-typed)
    (set listing false)
    (refresh-index))

  (defn jump [number]
    (set typed "")

    (if (or (< number 1) (> number total))
      (do
        (status :warning
                (string "There is no slide " number ". Slides run from 1 to " total "."))
        (when notes-viewer (refresh-notes)))
      (when (go (- number 1))
        (set listing false)
        (status :info (string "Slide " number " of " total ".")))))

  (defn move-highlight [target]
    (cond
      (< target 0) (status :info "This is the first slide.")
      (>= target total) (status :info "This is the last slide.")
      (do
        (set highlight target)
        (refresh-index))))

  (defn page-index [direction]
    (def page (div highlight index-page-size))

    (cond
      (and (> direction 0) (>= (+ page 1) (index-pages slides)))
      (status :info "This is the last page of the index.")

      (and (< direction 0) (= page 0))
      (status :info "This is the first page of the index.")

      (do
        (set highlight
             (min (- total 1) (max 0 (+ highlight (* direction index-page-size)))))
        (refresh-index))))

  # A step key clears a typed number first. While the index shows, Up and Down move the highlight
  # and every other step key turns the page, so the palette's step commands page too.
  (defn step [direction input]
    (clear-typed)

    (cond
      (not listing) (go (+ index direction))
      (or (= input :up) (= input :down)) (move-highlight (+ highlight direction))
      (page-index direction)))

  (defn end-slide [target]
    (clear-typed)

    (if listing
      (do
        (set highlight target)
        (refresh-index))
      (go target)))

  (defn handle [event]
    (case (event :name)
      :next-slide (step 1 (event :input))
      :previous-slide (step -1 (event :input))
      :first-slide (end-slide 0)
      :last-slide (end-slide (- total 1))
      :zoom-slide (zoom-slide viewer)
      :stop-presentation (set running false)

      :go-to-slide
      (if-let [digit (digit-of (event :input))] (type-digit digit) (open-index))

      :jump-to-typed-slide
      (cond
        (not (empty? typed)) (jump (number-of typed))
        listing (jump (+ highlight 1)))

      :clear-typed-slide
      (cond
        listing (close-index)
        (not (empty? typed)) (clear-typed))))

  (while running
    (def [ok event] (protect (uniterm/next-command reader poll-millis)))

    (cond
      ok
      (do
        (set failures 0)
        (set now (clock))

        (def [handled result]
          (protect
            (do
              (expire-typed)
              (when event (handle event)))))

        (unless handled
          (when (interrupted? result) (error result))
          (status :error (string "The presenter hit an error: " (describe result)))))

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

# Every byte outside the unreserved set becomes %XX, so a name with a space, a #, a %, a ), or any
# other byte reads back as one path in an image address. The #page= fragment is added after this,
# so a # in a name never starts one.
(defn- percent-encode [name]
  (def out @"")

  (each byte name
    (if (or (<= 0x30 byte 0x39) (<= 0x41 byte 0x5a) (<= 0x61 byte 0x7a)
            (= byte 0x2d) (= byte 0x2e) (= byte 0x5f) (= byte 0x7e))
      (buffer/push-byte out byte)
      (buffer/push out (string/format "%%%02X" byte))))

  (string out))

# A name a slide can carry: no control character, which the command already leaves out of a folder
# listing and which a file's own name may still hold.
(defn- plain-name? [name]
  (nil? (peg/match first-control name)))

# One slide per page of a PDF. A page with an outline title shows it as the slide's title in the
# index, and a page with none lists by number. The slide shows the page as an image of the PDF in
# the deck's folder.
(defn- pdf-deck []
  (def name (uniterm/input-name))
  (def pages (uniterm/input-pages))
  (def titles (pages :titles))
  (def slides @[])

  (def plain (plain-name? name))

  (when plain
    (def address (percent-encode name))

    (for at 0 (pages :count)
      (def number (+ at 1))
      (def text (string "![Page " number "](" address "#page=" number ")"))

      (array/push slides {:number number :top number :bottom number :text text
                          :title (get titles number) :notes "" :tagged false
                          :own-bytes (length text) :extra-bytes 0})))

  {:slides slides
   :problems (if plain
               (if (empty? slides) ["the PDF has no pages"] [])
               ["the PDF's name holds a control character, so no slide can name it"])
   :warnings [] :comments false})

# One slide per image of a folder, in the order the command listed them. The alt text is the
# escaped name, so a name shows as the characters it holds.
(defn- folder-deck []
  (def slides @[])

  (each name (uniterm/input-images)
    (def number (+ (length slides) 1))
    (def text (string "![" (escape-markdown name) "](" (percent-encode name) ")"))

    (array/push slides {:number number :top number :bottom number :text text :title nil
                        :notes "" :tagged false :own-bytes (length text) :extra-bytes 0}))

  {:slides slides
   :problems (if (empty? slides)
               [(string "the folder holds no image the viewer can show. A deck folder holds png, jpg,"
                        " jpeg, gif, webp, heic, tif, tiff, or bmp files.")]
               [])
   :warnings [] :comments false})

# The deck for the input file's kind. Each kind is checked in full before any pane opens. The
# command has already ended the run for any input over a limit in the header.
(defn- input-deck []
  (case (uniterm/input-kind)
    :text (check-deck (uniterm/input-text))
    :pdf (pdf-deck)
    :folder (folder-deck)))

(defn- present []
  (def deck (input-deck))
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

  (def tagged (find |($ :tagged) slides))
  (def notes (setup-displays tagged))

  (when notes
    (def [sent reason] (protect (show-notes notes (first slides))))

    (unless sent
      (when (interrupted? reason) (error reason))
      (warn (string "Speaker notes did not show: " (describe reason)))))

  (when (and (deck :comments) (not tagged))
    (print "To add speaker notes, start a block comment with <!-- notes:."))

  (print "Presenting " (length slides) (if (= (length slides) 1) " slide" " slides")
         " in the pane to the right of this terminal.")
  (print "Next Slide: Right, Down, Page Down, or Space. Previous Slide: Left, Up, or Page Up.")
  (print "Type a slide number and press Return to jump. Home and End show the first and last slide.")
  (print "Go to Slide in the palette shows an index of titles. Escape closes it.")
  (print "Zoom Slide: Z or its command in the palette. Zoom Pane ends a zoom of another pane.")
  (print "Both step commands are in the command palette, which also has Stop Presentation.")
  (print "To end the presentation, run Stop Presentation, or press Ctrl-C in this terminal.")
  (print "You may disconnect this terminal now. Stepping, Stop, and images keep working.")
  (flush)

  (step-loop reader viewer slides folder notes)

  (print "The presentation ended. The pane keeps the last slide.")
  (flush))

(present)
