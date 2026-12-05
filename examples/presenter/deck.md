# A Talk in the Terminal

Press Space, the arrow keys, or Page Down to step. Press Z to zoom the slide.

<!-- notes:
Introduce the talk. The notes stay on the primary display when a separate
audience display is attached.
-->

---

## What a slide is

- A slide is the text between two `---` lines
- A heading, a list, a table, a code block, or an image goes in a slide
- A `---` right under a line of text is a heading underline, so it never splits

Setext Heading
---

The line above is a heading, and this is still the same slide.

---

## Code keeps its dashes

```text
---
a line of three dashes inside a fence never splits a slide
---
```

<pre>
---
neither does one inside a pre block
---
</pre>

---

## Images

![A strip of color][chart]

Images load only from inside the folder this deck is in.

---

## A table

| Key        | Action         |
| ---------- | -------------- |
| Right      | Next slide     |
| Left       | Previous slide |
| Page Down  | Next slide     |
| Page Up    | Previous slide |
| Space      | Next slide     |

<!--
A note for the author. This comment holds a blank line and a separator.

---

It still never splits the slide, and it shows nothing.
-->

---

## The end

Run Stop Presentation from the command palette to leave.

[chart]: chart.png "A strip of color"
