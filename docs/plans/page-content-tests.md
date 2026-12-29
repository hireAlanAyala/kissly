# Testing what a page has, piece by piece

An idea of the owner's, 2026-12-29: "we can write HTML content UI tests, and
attribute or UI value tests, using our primitives today. Like: after this thing is
submitted, this new UI piece should be present, and it should have these attribute
values, or signals. This would be a great UI test in a real app. And needs no
browser, as long as we trust the styling of it."

Not built. The words are chosen; the detail is to be designed.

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

## The words

CSS selectors, not text matched against the HTML (shown to the owner,
2026-12-29). `disabled` and `disabled=""` are one thing to a browser and two
texts; an added class would break a test when nothing is wrong; and a text
cannot say "inside this". A selector says all of it, is known to everybody, and
the program that opens pages in our tests reads it already.

```
ann opens /bookings/$a
    shows button:disabled "Pay"
    shows #booking "Cancelled"
    shows a[href="/bookings/$a/receipt"]
    shows #email[aria-invalid="true"]
    hides #cancel
    shows 3 #rooms li
```

A selector, and the text it holds when that matters. A number before it is
exactly so many. `shows "Cancelled"` alone stays what it is. The count is the
one word that is ours.

## To settle when it is designed

- **An element has to have a name a test can use.** An `id` is plain and exists. A
  class or a path through the page breaks when the page is moved about: the
  guide recommends the `id`, and nothing is forbidden.
- **A signal, or what it changes?** A test of what the person meets (the text, the
  button that is disabled) goes on working when the page is written another way. A
  signal's own value is worth a word only where nothing on the page shows it.
- **A misspelt name must not pass.** `hides #cancle` is true of every page. `hides`
  has the rule for text already: some test must `shows` the same thing.
- **What it takes on trust**: the style sheet. A piece hidden by a class reads as
  shown; a button under another one reads as there. Said in the guide today.
- **The least that is worth having**: text in a place, and an attribute of an
  element. Then one real application's pages, to see what else is missed.
