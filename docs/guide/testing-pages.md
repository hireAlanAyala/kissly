# Pages in a test

`ann GET /orders/$order` sends a request and reads the answer. It does
not run the page. A button that sends pounds where the action takes
pence passes every such test: no test pressed it.

`opens` gives a person a page that stays open and runs its own script.
Then they press and type on it:

```test
ann opens /orders/$order
    -> get_order ok
    shows "payment: declined"
ann clicks "Try the payment again"
    -> retry_payment ok
    shows "payment: charging"
    hides "Try the payment again"
let key_new = SELECT charge_key FROM orders WHERE id = $order
charge_payment $order ends payment_charged {"charge_id": "ch_1"}
    given {"amount": 3998, "key": "$key_new"}
    -> ok
ann sees
    shows "payment: paid (ch_1)"
```

- **`ann opens /orders/$order`** goes to the address, as a link does.
  The `->` under it is the action that answered. The page stays open
  until Ann opens another, or follows a link.
- **`ann clicks "Try the payment again"`** presses the one button or
  link that says exactly this, or whose `aria-label` does: of four buttons
  "free", `clicks "Red Room at 18:00"` presses one. Each `->` under it is a request the
  press sent, in the order sent: the action and its status. The test
  does not say what the request holds. The page's script does.
- **`-> nothing`** is for a press that sends no request.
- **`ann types "Lamp" in "Name"`** puts the text in the one field with
  this label, `aria-label`, placeholder or `name`. For a list, the text is the choice
  a person reads. `types "$code" in "Code"` types the value of the name.
  A text typed sends nothing, so it needs no `->`.
- **`ann sees`** does nothing and looks at her page as it is now.

`shows` and `hides` under these steps read the open page, after its
script ran and every answer arrived.

## A form, and a second person

Bob has the shop's home page open. Ann fills its form in:

```test
bob opens /
    -> page_load_dashboard ok
    shows "No products"
ann opens /
    -> page_load_dashboard ok
ann types "Lamp" in "Name" in #add-product
ann types "1999" in "Price, in cents"
ann types "5" in "Stock"
ann clicks "Add product"
    -> create_product ok
    shows "Lamp — $19.99 — inv: 5"
    shows #message "Product added."
expect SELECT name, price_cents, inventory FROM products
    -> Lamp, 1999, 5
bob sees
    shows "Lamp — $19.99 — inv: 5"
    hides "No products"
```

What the form sent is what the page's script made of what Ann typed.
Had it sent 19 where the action takes 1999, the `expect` would say so.

Bob's page changed and no step of his asked for it. It is a
[live page](live-partial-updates.md), and is sent the change at the end
of the step that made it. It stays live while time passes.

That page has two fields called "Name". A step that names two fails
and lists them. Say which with `in #id`: an id of the field's own, or
of something it is in.

A timer of the page fires when the test lets its time pass (`after
2s`), and never by itself.

## An element of the page

`shows "Product added."` passes wherever the page says it. A CSS
selector before the text says where; alone, it says the element is
there. Ann presses again, and the form is empty now:

```test
ann clicks "Add product"
    -> create_product invalid
    shows #name-error "Give it a name."
    hides #message "Product added."
    shows 1 [id^="product-"]
```

- The selector is CSS's own, and says what an element is too:
  `button:disabled`, `a[href="/orders/$order"]`,
  `#email[aria-invalid="true"]`.
- A number first is exactly so many: one product here, not two.
- `hides` is none, or none that says the text. Some test must `shows`
  the same selector, with that text: misspelt, a `hides` would always pass.
- Under a request (`ann GET /`) these lines read its answer. An update
  is a piece of a page: ask what stands around an element (`#rooms li`)
  of an open page.
- A `$name` is a value, in quotes or in an id: `#$order`.
- Give what you test an `id`: a class or a path breaks when the page is
  moved about.
- What the page hides does not match, so no line asks for `[hidden]`.
  A style sheet is not seen:
  `.error` says the class is there, not that the text is red.

## When a step fails

You are shown the page, every request the pages sent in that step with
what answered, and what Kissly's script reported:

```output
failed: a press sends another status
 --> tests/f00.test:6:20
  |
5 | ann clicks "Add"
6 |     -> create_item ok
  |                    ^^ it answered `name_missing`
  |
  = page:
      Items
      Name
      Add
      Give the item a name.
      No items yet.
  = sent: ann POST /items/6661a6e95835a8a772de33647e595636 {"name":""} -> create_item name_missing
```

A step fails too, whatever it expects, when a script of an open page
throws. A script that does not end fails its step after 30 seconds.

## What a page test is not

**It is not a browser.** The page runs in node, on a library (jsdom)
that knows the page's elements and runs its script, and draws nothing.
So a page test does not see how a page looks.

- **Hidden** is `hidden`, a closed `<details>` or `<dialog>`, and the
  element's own `style` (`display: none`, `visibility: hidden`). What a
  rule of a style sheet hides is still read as shown.
- **Typing** sets the field and tells the page (`input`, `change`). It
  presses no keys: a page that waits for Enter is not reached.
- **No step chooses a file,** or answers a `confirm()` box. Test what
  such a press sends with a request step (`ann POST ...`, `packs`).

Some things a browser has and this page has not: sizes and places,
`localStorage`, a canvas, a video, a module script
(`<script type="module">`), a second window, a form the browser sends
by itself with POST. A step that uses one fails as **not tested here**,
and says which:

```output
failed: what the page of check does not have
 --> tests/f13.test:5:1
  |
5 | ann clicks "Keep"
  | ^^^ not tested here: ann's page uses what the page of `check` does not have
  |
  = note: the size or place of an element (`offsetWidth`)
```

A page that only has such a thing, and a step that does not use it, is
tested. We list what we know is missing; jsdom may differ from a
browser in ways we have not met. Open the page in `kissly dev` too.

**The page's script runs as your own code.** It is not shut in: like
your actions, it runs on your machine with your files and environment.
Test pages whose scripts you would run yourself.

## What is installed

The first `check` that plays a test with `opens` installs jsdom
(29 packages, 23 MB) into `framework/pages/`, with `npm ci`, from npm's
registry or its cache on your machine.

- The versions and their checksums are in a lockfile that `kissly`
  carries. No package's install script is run.
- It is used by `check` alone: no part of your server, or of your
  `package.json`.
- With no network and no cache it cannot be installed, and `check`
  says so. A test that opens no page still runs by its name:
  `kissly check tests/votes.test`.
