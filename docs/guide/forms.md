# Forms

Each field has a signal. The field shows the signal, and puts what the person
does into it. The form's `onsubmit` sends them all to an action.

## Every kind of field

```html
<script type="kissly">
sig name = "";
sig meal = "";
sig seats = "1";
sig child = false;
sig way = "";
sig note = "";
sig message = "";
let id = genId();
async function add() {
  await action.add_guest(id, { name, meal, seats: Number(seats), child, way, note });
  id = genId();
}
</script>
<form onsubmit="add()">
  <label for="name">Name</label>
  <input id="name" value="{{name}}" oninput="name = this.value">

  <label for="meal">Meal</label>
  <select id="meal" value="{{meal}}" onchange="meal = this.value">
    <option value="">Choose</option>
    <option value="meat">Meat</option>
    <option value="fish">Fish</option>
    <option value="plants">Plants</option>
  </select>

  <label for="seats">Seats</label>
  <input id="seats" type="number" min="1" max="10" value="{{seats}}" oninput="seats = this.value">

  <label><input type="checkbox" checked="{{child}}" onchange="child = this.checked"> A child's chair</label>

  <fieldset>
    <legend>You come by</legend>
    <label><input type="radio" name="way" value="train" checked="{{way === 'train'}}" onchange="way = 'train'"> Train</label>
    <label><input type="radio" name="way" value="car" checked="{{way === 'car'}}" onchange="way = 'car'"> Car</label>
  </fieldset>

  <label for="note">Anything we should know?</label>
  <textarea id="note" oninput="note = this.value">{{note}}</textarea>

  <button>Add</button>
</form>
<p role="status">{{message}}</p>
```

| Field | It shows | It sets |
|---|---|---|
| Text, email, date, number | `value="{{name}}"` | `oninput="name = this.value"` |
| `<textarea>` | `{{note}}` between its tags | `oninput="note = this.value"` |
| `<select>` | `value="{{meal}}"` on the `<select>`, no `selected` | `onchange="meal = this.value"` |
| Checkbox | `checked="{{child}}"` | `onchange="child = this.checked"` |
| Radio button | `checked="{{way === 'car'}}"` | `onchange="way = 'car'"` |

- **Both halves, always.** A field that sets a signal and does not show it is
  refused by the build (`client_mirror_not_bound`): the page could show one
  thing and send another.
- **A field gives text, a number field too.** Keep it as text, and make the
  number when you send it. An empty field is `Number("")`, which is 0: where
  0 is an answer, send `seats === "" ? null : Number(seats)`.
- **The browser does not send the form itself.** Enter and `required` work,
  and the page is not loaded again.
- **`{{ }}` stands in the file that has the `sig`.** Options that several
  pages share can come from a function in another file; the `<select>` with
  its `{{meal}}` cannot.
- **`id` is made once for each form**, so that a button pressed twice adds
  one guest ([sent twice](rules.md#sent-twice)).

What the fields hold is judged in the action, whatever `min` and `max` say:
a request can be written by hand. Its `render` empties the form when all went
well, and leaves it as it is when it did not:

```ts
// [handle] .add_guest
export function handle(ctx: HandleContext, db: WriteDb): string {
  const { name, meal, seats, child, note, way } = ctx.data;
  if (name === "" || name.length > 100) return "name_missing";
  if (!["meat", "fish", "plants"].includes(meal)) return "meal_missing";
  if (!["train", "car"].includes(way)) return "way_missing";
  if (!Number.isInteger(seats) || seats < 1 || seats > 10) return "seats_wrong";
  if (ctx.prefetched.existing) return "ok";
  db.execute("INSERT INTO guests (id, name, meal, seats, child, note, way) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
    [ctx.id, name, meal, seats, child ? 1 : 0, note, way]);
  return "ok";
}

// [render] .add_guest
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.sig({ name: "", meal: "", seats: "1", child: false, note: "", way: "", message: `${ctx.data.name} is on the list.` }); return;
    case "name_missing": page.sig({ message: "Give a name." }); return;
    case "meal_missing": page.sig({ message: "Choose a meal." }); return;
    case "way_missing": page.sig({ message: "Say how you come." }); return;
    case "seats_wrong": page.sig({ message: "From 1 to 10 seats." }); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
```

## Say what is wrong, beside each field

Somebody whose name is too long is told so beside the name, and keeps what they
typed. So `route` does not judge it: its `null` is answered "This could not be
done". One function has a message for every field, `""` for one that is fine.
`handle` calls it to decide, and `render` to say:

```ts
export function product_problems(product: any) {
  const problems = { name_error: name_problem(product.name), price_error: "" };
  if (!Number.isSafeInteger(product.price_cents) || product.price_cents < 0) {
    problems.price_error = "A price is a whole number of cents.";
  } else if (product.price_cents > price_cents_max) {
    problems.price_error = `A price is at most ${price(price_cents_max)}.`;
  }
  return problems;
}

export function any_problem(problems: Record<string, string>): boolean {
  return Object.values(problems).some((message) => message !== "");
}
```

The action. An edit of a product uses the same function, so the two cannot
differ:

```ts
// [route] .create_product
// match POST /products
export function route(req: RouteRequest): RouteResult | null {
  const parsed = JSON.parse(req.body || "{}");
  if (parsed === null || typeof parsed !== "object") return null;
  const id = String(parsed.id || "");
  if (!/^[0-9a-f]{32}$/.test(id)) return null;
  return { id, data: { id, name: parsed.name, price_cents: parsed.price_cents } };
}

// [prefetch] .create_product
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { existing: db.query("SELECT id FROM products WHERE id = ?1", [ctx.id]) };
}

// [handle] .create_product
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (any_problem(product_problems(ctx.data))) return "invalid";
  if (ctx.prefetched.existing) return "version_conflict";
  db.execute("INSERT INTO products (id, name, price_cents) VALUES (?1, ?2, ?3)",
    [ctx.id, ctx.data.name, ctx.data.price_cents]);
  return "ok";
}

// [render] .create_product
export function render(ctx: RenderContext, page: Page): void {
  const problems = product_problems(ctx.data);
  switch (ctx.status) {
    case "ok":
      page.sig({ ...problems, name: "", price: "", message: "Product added." });
      return;
    case "invalid":
      page.sig({ ...problems, message: "" });
      return;
    case "version_conflict":
      page.sig({ ...problems, message: "Product already exists" });
      return;
  }
  throw new Error("unreachable: " + ctx.status);
}
```

The page has a signal for each field and one for its message:

```html
<script type="kissly">
sig name = "";
sig name_error = "";
sig price = "";
sig price_error = "";
sig message = "";
async function add() {
  const price_cents = price.trim() === "" ? null : Number(price);
  await action.create_product(null, { id: genId(), name, price_cents });
}
</script>
<form onsubmit="add()">
  <label for="name">Name</label>
  <input id="name" value="{{name}}" oninput="name = this.value">
  <p role="alert">{{name_error}}</p>
  <label for="price">Price, in cents</label>
  <input id="price" value="{{price}}" oninput="price = this.value">
  <p role="alert">{{price_error}}</p>
  <button>Add</button>
</form>
<p role="status">{{message}}</p>
```

- **Every answer sets every message**, on `"ok"` too. That takes away the message
  of a field that was put right.
- **What was typed stays**, as the answer sets no signal that holds it.
- **A field that was not sent is `undefined` in `handle`**, and one that was no
  number is `null`. The function answers for both.
- **`prefetch` runs first, with whatever was typed.** Make a value that a query
  takes a string in `route`: `String(parsed.email || "")`.
- **More than the project's `body_max` reaches no handler.** The page shows a
  notice that names the limit.
- **With the page's script off** (`ctx.call` is `null`), an answer cannot set a
  signal. If the action is to work then too, write the messages as markup.

## A form for each row

A list has as many forms as rows, and a signal is one for the whole page. So
these fields have no signal. The row's id is in an attribute, and the
function reads the field from the form it is given:

```ts
  const rows = guests.map((guest) => `<li id="guest-${guest.id}">${guest.name}
  <form data-id="${guest.id}" onsubmit="seat(this)">
    <label for="table-${guest.id}">Table</label>
    <input id="table-${guest.id}" name="table" type="number" value="${guest.table_number || ""}">
    <button>Seat</button>
  </form>
</li>`);
```

```js
async function seat(form) {
  await action.seat_guest(form.dataset.id, { table_number: Number(form.elements.table.value) });
}
```

- `this` in `onsubmit` is the form, and in a button's `onclick` the button.
- The first value is the server's, `${...}`, not a signal's.
- Give the `<li>` and the field an `id`. When a [live page](live-partial-updates.md)
  is sent again, what somebody is typing in a row stays.
