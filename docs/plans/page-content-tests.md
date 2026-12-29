# Testing what a page has, piece by piece

An idea of the owner's, 2026-12-29: "we can write HTML content UI tests, and
attribute or UI value tests, using our primitives today. Like: after this thing is
submitted, this new UI piece should be present, and it should have these attribute
values, or signals. This would be a great UI test in a real app. And needs no
browser, as long as we trust the styling of it."

Not designed. The words below are a sketch: new words of a test go to the owner
first (`../internal/decision-test-format.md`).

## What works today

A test opens a page, types, presses, and reads the text that is there afterwards
(`../guide/testing-pages.md`). The page's own script runs, in node, with no browser:

```
ann clicks "Add product"
    -> create_product ok
    shows "Lamp"
```

So "after this is submitted, this new piece is there" can be said now, for text.

## What cannot be said

- **Where the text is.** `shows "Lamp"` passes when Lamp stands anywhere: in the
  list, or in an error about it.
- **What an element holds that is not text**: that a button is disabled, that a link
  goes to the right address, that a field was emptied, that a box is ticked, that
  `aria-invalid` is set.
- **What a signal holds** after an answer.
- **How many there are**: one new row, and not two.

## A sketch

`in #id` exists already for the fields of `types`. The same words would say where:

```
ann clicks "Cancel this booking"
    -> cancel_booking ok
    shows "Cancelled" in #booking
    shows #pay disabled
    shows #receipt href="/bookings/$a/receipt"
    hides #cancel
```

## To settle when it is designed

- **An element has to have a name a test can use.** An `id` is plain and exists. A
  class or a path through the page breaks when the page is moved about.
- **A signal, or what it changes?** A test of what the person meets (the text, the
  button that is disabled) goes on working when the page is written another way. A
  signal's own value is worth a word only where nothing on the page shows it.
- **A misspelt name must not pass.** `hides #cancle` is true of every page. `hides`
  has the rule for text already: some test must `shows` the same thing.
- **What it takes on trust**: the style sheet. A piece hidden by a class reads as
  shown; a button under another one reads as there. Said in the guide today.
- **The least that is worth having**: text in a place, and an attribute of an
  element. Then one real application's pages, to see what else is missed.

It would serve the crawl that acts like a person too: the failing run it writes out
could say what the page had.
