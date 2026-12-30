# Testing what a page has, piece by piece

An idea of the owner's, 2026-12-29: "we can write HTML content UI tests, and
attribute or UI value tests, using our primitives today. Like: after this thing is
submitted, this new UI piece should be present, and it should have these attribute
values, or signals. This would be a great UI test in a real app. And needs no
browser, as long as we trust the styling of it."

Built, 2026-12-29. The words are the owner's and were not changed. This page is
what was built and why; for a person who writes tests,
`../guide/testing-pages.md`, "An element of the page".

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
exactly so many. `shows "Cancelled"` alone stays what it is, read and played by
the code that read and played it before. The count is the one word that is ours.

## How a line is read (`src/check_has.zig`)

What follows `shows` or `hides` is read so, and no line has two readings:

1. It begins with `"`: the line of before, untouched. No selector begins with a
   quote.
2. Else a first word of digits with more after it is the count. No selector
   begins with a digit. Refused: `0` and a leading zero (`shows 0` is `hides`,
   and one thing has one spelling), more than 1,000, and any count under `hides`
   ("not exactly three" is nothing a person sees).
3. The selector follows, scanned once: the depth of `[` and `(`, the quote open
   inside them, and `\`, which takes the next byte. The first `"` outside every
   bracket begins the text. CSS has no string there, so this is no guess:
   `a[title="say (hi)"] "Pay"` is a selector and a text. A `'` there, a bracket
   left open and one that closes nothing are refused, naming it.
4. At most 256 bytes of selector: it is shown on one line of a failure.
5. What no page of `check` has is refused by name: `:hover`, `:active`,
   `:focus-visible`, `:visited` and the pseudo-elements. They match nothing here,
   so `hides` would always pass.

A `$name` in the selector is its value at the step, as in `in #order-$order`, and
must have one by then. `$=` of `[href$="/receipt"]` is no name. A list of steps
takes none in a selector.

## What matches (`src/check_pages_has.zig`, `packages/pages`)

One rule of what matches, one function for an open page and for an answer
(`unseen` in `page_code.mjs`): **what the page hides never matches.** `hidden`, a
closed `<details>` or `<dialog>`, the element's own `display: none`, and
`visibility: hidden` unless a child sets it back. `html`, `body`, the head and
what is in it, and the choices of a `<select>` are not hidden and match. What is
in a `<template>` is no element of the page. A selector that itself asks for
`[hidden]` can never match and is refused when read.

| Line | Holds when |
|---|---|
| `shows S` | at least one element matches |
| `shows S "t"` | at least one matching element says `t` |
| `shows N S` | exactly N match |
| `shows N S "t"` | exactly N matching elements say `t` |
| `hides S` | none matches |
| `hides S "t"` | no matching element says `t` |

"Says" is the text line's own code (`check_page.text_of`, `says`) on the
element's markup: a field's value, `alt`, `title` and `aria-label` count, and
spaces fold the same. The markup of one line's matches is at most 4 MiB
together; past it the step fails and says so.

## A misspelt selector must not pass (`src/check_shown.zig`)

`hides #cancle` holds on every page. As for text: `hides S` needs some test to
`shows` the same selector, and `hides S "t"` needs a `shows` of the same selector
with a text that says `t`. Refused before any test runs (`hides_unmatched`).

- **The same selector is the same text**, spaces folded, each `$name` as any
  `$name`. Not the same meaning: nothing knows without a page that
  `button[disabled]` is `button:disabled`, and a rule that guessed would pass a
  misspelling.
- **The pair must be shown together.** With the selector shown in one place and
  the text in another, `hides #total "Cancelled"` meant for `#status` would pass.
- `shows button "Pay"` does not serve `hides button:disabled "Pay"`. The honest
  test has both states somewhere: disabled before the form is filled, not after.

## After a request too

`ann POST ...` then `shows #booking "Cancelled"` works. The program that opens
pages answers there too, parsing the answer with no script run. A second HTML
parser and CSS engine in Zig were the alternative: two engines that must agree
are where tests pass wrongly.

- **Cost.** Nothing for a project with no selector line. A selector line counts
  as wanting the program, as `opens` does: jsdom once (23 MB), and the program's
  start once a run. Measured on a scaffold: a test of requests with selectors,
  0.94 s; the same with texts, 0.88 s.
- **An update's pieces are each asked alone**, as nothing says here where the
  page would put them, each parsed as a part of a page with a doctype, so ids
  keep their letter case. A selector that asks what stands around its element
  (`check_has.around`: a combinator at any depth, `:nth-*`, `:first-*`,
  `:last-*`, `:only-*`, `:root`, `:scope`, `:empty`, `:lang`, `:dir`) cannot be
  denied by a piece: a `hides` or a count with one fails and says to open the
  page, and so does a `shows` that no piece answers. A `shows` that matches
  inside a piece passes. One element by its own marks (`#cancel`,
  `button:disabled`) is answered.
- A text alone under a request still reads what the answer hides
  (`check_page.zig`): only an element's line leaves it out.

## Not valid CSS

Never a pass and never a crash. Before any test runs, every selector of the
tests and their lists is given to the program's own engine, each `$name` as an id
that begins with a digit; what it throws on is refused
(`page_selector_refused`). What only the step knows fails the step, in words.

**A `$name` is a value and never syntax** (`check_has.name_use`, `value_write`).
In quotes it is written as a CSS string; in an id, a class or an attribute's
value without quotes, as `CSS.escape` writes a name, so `#$order` is right for
an id that begins with a digit. Anywhere else (an element's name, `:nth-child`,
after a `\`) it is refused when the line is read.

**A question the program does not answer** (30 seconds, a page nested thousands
deep, the program ended) is the step's failure, said once at the first line
that asked; the next test starts the program anew.

## What did not change

- Requests `check` makes up, and failures it keeps as tests, carry no page
  lines. `--keep` writes rows after a test passed. The audit list counts
  actions, statuses and asserts.
- `kissly repl` starts no program for pages: a step with a selector line is
  refused in words, as `opens` is.

## A failure's words

The caret is under what does not hold: the selector, the count or the text.

| Case | Said | Note |
|---|---|---|
| `shows S`, none | `no element of the page matches` | the nearest thing |
| it matches what is hidden | `the element that matches is hidden` | the element |
| none says the text | `the element that matches does not say it` | `it says: ...` |
| a count | `there are 2`, `there is 1` | |
| a count with a text | `1 of the 2 that match say it` | |
| `hides S` | `the page has it` | the element |
| `hides S "t"` | `an element that matches says it` | the element |
| an update asked what is around | `an update does not say what is around an element` | its pieces, and `opens` |
| no answer in 30 seconds | `the page did not answer this selector in 30 seconds` | name it by its `id` |
| a page thousands deep | `the page is nested too deep to look for an element in it` | |
| the program ended | `the program that runs the pages ended as it looked for this` | |

The nearest thing: the selector's parts are left out one at a time from the last,
and the first that then matches is shown (``without `:disabled` it matches
<button id="pay">Pay</button>``). Else an `#id` the page has not; under a
request, that the answer is an update.

## Not built, and found on the way

- **A signal's own value** has no word. What the person meets (the text, the
  disabled button) is tested; a word for a signal waits for a page where nothing
  shows it.
- **The style sheet is taken on trust.** A piece hidden by a class reads as
  shown. Said in the guide.
- A choice of a list that is not the chosen one is not in the list's text, on an
  open page or in an answer; as an element it matches (`shows 2 #size option`).
- `[value="Lamp"]` sees the markup's attribute, not what was typed. What a field
  holds is its text: `shows #name "Lamp"`.
- `shows Lamp`, its quotes forgotten, is refused when read, in the words of a
  text that is not in quotes: an element's name that begins with a capital
  letter. No element of HTML, SVG or MathML is written so.
- **Another word would help `[hidden]`.** That an element is there and not seen
  has no line: `hides #late` passes when it is absent too.
