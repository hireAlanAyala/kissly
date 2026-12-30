# What `check` says when it refuses a test

<!-- Written by `./zig/zig build check-errors` from
src/check_refusal.zig and src/check_refusal_examples.zig. Do not edit:
change the words there, and build this page again. -->

`kissly check` reads every test before it runs one. A test with a
mistake in its text, or one that asks for what your project does not
have, is not run. The other tests are.

Look the error up by the name in `error[...]`. Each section below is
one name, with an example as `check` prints it:

- `-->` is the file, the line and the column.
- The caret is under the exact text, with what is wrong with it.
- `= why:` is why the rule exists.
- `= help:` is what to write. It names your own actions, statuses and
  paths.

`error[step_new]` and `error[reach_lost]` are not about a test's text:
[what `check` finds on its own](testing-check.md#two-errors-that-stop-check).

## `character`

```
error[character]: a test's file is text
 --> tests/paid_order.test:1:19
  |
1 | test: a paid order? cannot be cancelled
  |                   ^ this byte
  |
  = why: a byte that is not shown would make two tests that look the same differ
  = help: save the file as UTF-8; in quotes, JSON writes a control character as \u0007
```

## `limit`

```
error[limit]: a test is over a limit
 --> tests/paid_order.test:3:7
  |
2 |
3 | after 8785h
  |       ^^^^^ more than a year
  |
  = why: every run is bounded, so that a mistake cannot make one run for ever
  = help: one `after` is at most 366 days, 8784h
```

Every limit of a test is in [the limits](reference-limits.md).

## `name_missing`

```
error[name_missing]: a test has no name
 --> tests/paid_order.test:1:1
  |
1 | ann GET /products
  | ^^^^^^^^^^^^^^^^^ not a name
  |
  = why: the name says what must hold, and is what a failure is shown under
  = help: the first line is the test's name: `test: the stock is back after a cancel`
```

## `name_repeated`

```
error[name_repeated]: a file holds two tests
 --> tests/paid_order.test:5:1
  |
4 |
5 | test: a cancelled order gives its stock back
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ a second name
  |
  = why: each test starts from an empty database, and is run by its file's name
  = help: put this test in a file of its own in tests/
```

## `steps_missing`

```
error[steps_missing]: a test has no steps
 --> tests/paid_order.test:1:7
  |
1 | test: a paid order cannot be cancelled
  |       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ no step follows
  |
  = why: a test that does nothing passes whatever the application does
  = help: a step begins its line, and is one of: `ann GET /orders`, `ann POST /orders {...}`, `<worker> $id ends <action> {...}`, `expect SELECT ...`, `let name = SELECT ...`, `at 2026-12-26 10:00`, `after 10m`, `<cron> runs 20s late`, `ann packs $photo jpg 48213 private`, `ann plays <list> {...}`
```

## `step_unknown`

```
error[step_unknown]: a line is not a step
 --> tests/paid_order.test:3:1
  |
2 |
3 | wait 5m
  | ^^^^^^^ not a step
  |
  = why: a line passed over would be a test that says less than it reads
  = help: time goes on with `after 5m`, or to a time of day with `at 2026-12-26 10:00`
```

## `name_form`

```
error[name_form]: a name is not one
 --> tests/paid_order.test:3:1
  |
2 |
3 | Ann GET /products
  | ^^^ not a person's name
  |
  = why: names are told from the format's words and from text by their form
  = help: a name is lowercase letters, digits and `_`, no digit first, at most 255 characters; `expect`, `let`, `at`, `after`, `shows`, `hides`, `ends`, `given`, `plays`, `packs` and `test` are the format's own
```

## `method_unknown`

```
error[method_unknown]: a request's method is not one
 --> tests/paid_order.test:3:5
  |
2 |
3 | ann PATCH /orders/$order
  |     ^^^^^ not a method
  |
  = why: the server refuses every other method before it reaches an action
  = help: a request is GET, POST, PUT or DELETE
```

## `path_form`

```
error[path_form]: a request's path is not one
 --> tests/paid_order.test:3:9
  |
2 |
3 | ann GET orders/$order
  |         ^^^^^^^^^^^^^ not a path's
  |
  = why: the path is sent as it is written: a browser would send another
  = help: a path begins with `/` and is written as in a browser's address, a space as `%20`; `$order` in it is that value
```

## `body_form`

```
error[body_form]: a step's data is not a JSON object
 --> tests/paid_order.test:3:19
  |
2 |
3 | ann GET /products {}
  |                   ^^ a GET's body
  |
  = why: the server refuses such a body before the action is run
  = help: a GET sends no body: put what it asks for in its path, or use POST
```

## `ending_form`

```
error[ending_form]: a step does not say how a worker ended
 --> tests/paid_order.test:5:23
  |
4 |     -> create_order ok
5 | charge_payment $order ends
  |                       ^^^^ ends how?
  |
  = why: a worker names one of its actions, throws, runs out of time, or its process is lost
  = help: write `charge_payment $order ends payment_charged {...}`, or `ends threw`, `ends timed out`, `ends no answer`
```

## `given_form`

```
error[given_form]: a step does not say what a worker was given
 --> tests/paid_order.test:6:11
  |
5 | charge_payment $order ends payment_charged
6 |     given [3998]
  |           ^^^^^^ not one JSON object
  |
  = why: a worker is given one JSON object, and it is compared whole: anything else could only fail
  = help: write the whole of the data its action passed, as one JSON object: `given {"amount": 3998, "key": "$order"}`
```

## `sql_form`

```
error[sql_form]: a step's SQL is not a SELECT
 --> tests/paid_order.test:3:8
  |
2 |
3 | expect DELETE FROM orders
  |        ^^^^^^^^^^^^^^^^^^ not a SELECT
  |
  = why: a test reads the database and never writes to it: rows are made as the application makes them
  = help: write a query of your database: `SELECT inventory FROM products WHERE id = $lamp`; a value alone is `SELECT 1999`
```

## `let_form`

```
error[let_form]: a `let` is not written as one
 --> tests/paid_order.test:3:10
  |
2 |
3 | let code SELECT code FROM login_codes
  |          ^^^^^^ no `=` after the name
  |
  = why: it gives a name to the one value of a query
  = help: write `let code = SELECT code FROM login_codes`, and `$code` where it is used
```

## `time_form`

```
error[time_form]: a step's time is not one
 --> tests/paid_order.test:3:7
  |
2 |
3 | after 1d
  |       ^^ not a length of time
  |
  = why: the clock stands still but for these steps, so their time is exact
  = help: write one number and its unit: `after 30s`, `after 10m` or `after 24h`
```

## `expectation_place`

```
error[expectation_place]: an expectation is out of place
 --> tests/paid_order.test:4:5
  |
3 | after 10m
4 |     -> get_order ok
  |     ^^ of a step that answers nothing
  |
  = why: what is expected belongs to the step above it
  = help: `let`, `at`, `after`, `packs` and `runs late` have no `->`
```

## `answer_missing`

```
error[answer_missing]: a step does not say what is expected
 --> tests/paid_order.test:3:1
  |
2 |
3 | ann GET /products
  | ^^^^^^^^^^^^^^^^^ no `->` under it
  |
  = why: a step that fails without a word would leave the next ones to explain it
  = help: write the action the path reaches and the status it answers: `-> create_order ok`
```

## `answer_form`

```
error[answer_form]: a step's `->` is not an answer
 --> tests/paid_order.test:4:8
  |
3 | ann GET /products
4 |     -> list_products
  |        ^^^^^^^^^^^^^ one word
  |
  = why: it is compared whole with what the application answers
  = help: write the action the path reaches and the status it answers: `-> create_order ok`
```

## `page_text_form`

```
error[page_text_form]: a page's text is not in quotes
 --> tests/paid_order.test:5:11
  |
4 |     -> list_products ok
5 |     shows "Lamp
  |           ^^^^^ not one quoted text
  |
  = why: the quotes say where the text ends, spaces included
  = help: write the text the page holds in double quotes: `shows "Order not found"`
```

The text is looked for in what a person reads: the page without its tags, `&amp;` as `&`, and spaces and line ends as one space. What a field holds, a picture's `alt`, a `title`, a `placeholder` and the texts an answer sets with `page.sig` count too.

## `page_has_form`

```
error[page_has_form]: a line that looks for an element is not written as one
 --> tests/paid_order.test:5:21
  |
4 |     -> list_products ok
5 |     shows #products 'Lamp'
  |                     ^ a text in single quotes
  |
  = why: the selector is read up to the text its element holds, and a line that can be read two ways would be compared with a page one way
  = help: the text an element holds is in double quotes: `shows #booking "Cancelled"`
```

A line that does not begin with a quote looks for an element: a CSS selector, to the line's end or to the text in double quotes that the element holds. An element's name that begins with a capital letter, `shows Lamp`, is read as a text whose quotes were forgotten.

## `page_selector_refused`

```
error[page_selector_refused]: a selector is not one a test's page answers
 --> tests/paid_order.test:5:12
  |
4 |     -> list_products ok
5 |     shows a:hover "Lamp"
  |            ^^^^^^ not seen by a test
  |
  = why: an element that cannot be looked for is never found: `hides` would pass, whatever the page has
  = help: `:hover` asks where the pointer is, and no step moves one. The page of `check` draws nothing: name what the page sets, an attribute or a state, as `[aria-current="page"]`, `:disabled`, `:checked`
```

Refused so by name: `:hover`, `:active`, `:focus-visible`, `:visited`, and every `::part`. So is `[hidden]` of the element looked for, as what a page hides matches nothing, and a `$name` that is not in an id, a class or the value of an attribute. A selector that is not CSS is refused under this name too, by the program that runs the pages, before any test is played.

## `page_step_form`

```
error[page_step_form]: a step on a page is not one
 --> tests/paid_order.test:3:12
  |
2 |
3 | ann clicks Pay
  |            ^^^ not a quoted text
  |
  = why: it names one button, link or field by the words a person reads on it
  = help: write the words on the button or the link, in double quotes: `ann clicks "Try the payment again"`; when two say the same, `in #id` after it
```

## `value_form`

```
error[value_form]: a row's value is not one
 --> tests/paid_order.test:4:8
  |
3 | expect SELECT inventory > 0 FROM products
4 |     -> true
  |        ^^^^ not a value
  |
  = why: a number and a text are different values to SQLite, so a row says which
  = help: a value is a number, null, a word, or text in double quotes; an id is compared in the SQL: `WHERE id = $lamp`; true and false are 1 and 0 in SQLite
```

## `packs_form`

```
error[packs_form]: a step does not say what file is added
 --> tests/paid_order.test:3:18
  |
2 |
3 | ann packs $photo html 48213 public
  |                  ^^^^ not a kind that is taken
  |
  = why: a file has a name in the test, a kind and a size, as one that a page sends
  = help: the kinds of file that are taken: avif, csv, docx, gif, heic, jpg, json, pdf, png, txt, webp, xlsx, zip
```

## `packs_access`

```
error[packs_access]: a step adds a file and does not say who may see it
 --> tests/paid_order.test:3:1
  |
2 |
3 | ann packs $photo jpg 48213
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^ private or public?
  |
  = why: a page says it of each file, `{ public: false }` or `{ public: true }`, and nothing is taken for you: a file shown to too many people cannot be taken back
  = help: end the line with `private`, for a file that only an action of yours shows (`page.pack`), or `public`, for one that anybody who has its name may see: `ann packs $photo jpg 48213 private`. Write the one that the page's `pack` says. Most files are private; a product's photo is public
```

## `from_form`

```
error[from_form]: a `from` does not name a file of kept rows
 --> tests/paid_order.test:3:6
  |
2 |
3 | from first_orders.sql
  |      ^^^^^^^^^^^^^^^^ not a file of kept rows
  |
  = why: the file's name says which migration its rows are of: they are put in after it, and every later migration then runs on them
  = help: name a file of tests/kept/ by the migration its rows are of: `from kept/0001_january.sql`. `kissly check --keep=tests/kept/0001_january.sql tests/<a test>.test` writes one
```

## `from_place`

```
error[from_place]: a `from` is not the line under the test's name
 --> tests/paid_order.test:4:1
  |
3 | at 2026-02-01 10:00
4 | from kept/0001_first_orders.sql
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ after a step
  |
  = why: it is where the test begins, and no step: a row is never put in half way
  = help: a test begins from kept rows or from none: write `from kept/0001_january.sql` once, on the line under `test: ...`
```

## `from_at`

```
error[from_at]: a test from kept rows does not say when it begins
 --> tests/paid_order.test:3:6
  |
2 |
3 | from kept/0001_first_orders.sql
  |      ^^^^^^^^^^^^^^^^^^^^^^^^^^ no `at` under it
  |
  = why: the rows hold times of the day they were kept, and a test that began before them would read a row made in its future
  = help: say when the test begins on the line under it, in UTC: `at 2026-02-28 12:00`. The rows hold times of their own, and no time is taken for them
```

## `list_name_missing`

```
error[list_name_missing]: a list of steps does not say what it does
 --> tests/sign_in.steps:1:1
  |
1 | they POST /login/request {"email": "$email"}
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ not a name
  |
  = why: a test that plays it shows its name alone, and this line is where a reader looks what it means
  = help: the first line says what the steps do: `steps: ask for a code by email, and give it back`
```

## `list_steps_missing`

```
error[list_steps_missing]: a list of steps has none
 --> tests/sign_in.steps:1:8
  |
1 | steps: ask for a code by email, and give it back
  |        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ no step follows
  |
  = why: a test that plays it would do less than it reads
  = help: a step begins its line, and is one of: `ann GET /orders`, `ann POST /orders {...}`, `<worker> $id ends <action> {...}`, `expect SELECT ...`, `let name = SELECT ...`, `at 2026-12-26 10:00`, `after 10m`, `<cron> runs 20s late`, `ann packs $photo jpg 48213 private`, `ann plays <list> {...}`
```

## `list_person`

```
error[list_person]: a step in a list is another person's
 --> tests/sign_in.steps:3:1
  |
2 |
3 | ann POST /login/request {"email": "$email"}
  | ^^^ not `they`
  |
  = why: a list is played by one person, whom the test names: whoever else acts would do so unseen by the test's reader
  = help: write `they`, who is whoever plays the list; what somebody else does is written in the test, or in a list that they play
```

## `list_plays`

```
error[list_plays]: a list of steps plays another
 --> tests/sign_in.steps:3:6
  |
2 |
3 | they plays sign_up {"email": "$email"}
  |      ^^^^^ a list in a list
  |
  = why: what a test does is found in one place beside it, and not in a chain of them
  = help: write the other list's steps here, or play both in the test, one line after the other
```

## `they_unknown`

```
error[they_unknown]: a step in a test is done by `they`
 --> tests/paid_order.test:3:1
  |
2 |
3 | they GET /products
  | ^^^^ who?
  |
  = why: `they` is whoever plays a list, and a test is played by nobody
  = help: write the person's name, `ann GET /orders`; `they` is for a list of steps, tests/<name>.steps
```

## `plays_form`

```
error[plays_form]: a step does not say which list is played, and with what
 --> tests/paid_order.test:3:11
  |
2 |
3 | ann plays sign_in.steps
  |           ^^^^^^^^^^^^^ not a list's name
  |
  = why: a list is found by its file's name, and each value it uses is given by name
  = help: write the list and the values it uses: `ann plays sign_in {"email": "ann@example.com"}`, which plays the steps in tests/sign_in.steps
```

## `list_unknown`

```
error[list_unknown]: a test plays a list of steps there is not
 --> tests/paid_order.test:3:11
  |
2 |
3 | ann plays sing_in {"email": "ann@example.com"}
  |           ^^^^^^^ no tests/sing_in.steps
  |
  = why: a list is a file of its own in tests/, played by its file's name
  = help: did you mean `sign_in`? The project's lists: sign_in
```

## `list_value_missing`

```
error[list_value_missing]: a list of steps is not given a value it uses
 --> tests/paid_order.test:3:11
  |
2 |
3 | ann plays sign_in
  |           ^^^^^^^ it uses `$email`
  |
  = why: nothing of the test is seen in a list but what the line gives it
  = help: write `ann plays sign_in {"email": ...}`; an id its steps make is a new `$name` of the test: `"id": "$order"`
```

## `list_value_unused`

```
error[list_value_unused]: a list of steps is given a value it does not take
 --> tests/paid_order.test:3:49
  |
2 |
3 | ann plays sign_in {"email": "ann@example.com", "name": "Ann"}
  |                                                 ^^^^ no step of `sign_in` uses it
  |
  = why: a value passed over would be a test that says more than it does
  = help: the values it uses: email
```

## `packs_unused`

```
error[packs_unused]: a step adds a file, and the project takes none
 --> tests/paid_order.test:3:12
  |
2 |
3 | ann packs $photo jpg 48213 private
  |            ^^^^^ no file is taken here
  |
  = why: no page, worker or render of it calls `pack`, so its server keeps no files and nobody can add one
  = help: a page adds one with `pack(input.files[0], { public: false })` in the data of an action's call: framework/guide/files.md
```

## `path_unknown`

```
error[path_unknown]: a request asks for a path no action has
 --> tests/paid_order.test:3:9
  |
2 |
3 | ann GET /order/$order
  |         ^^^^^^^^^^^^^ no action has GET /order/$order
  |
  = why: the server answers it before any handler, so it tests nothing of the application
  = help: the project's paths: GET /orders/:id, POST /orders, POST /orders/:id/cancel, GET /products, POST /login/request, POST /login/verify; an `:id` is a `$name`, in lowercase letters, digits and `_`, or 32 hex digits
```

A query string may follow a path: `ann GET /products?q=lamp`.

## `action_unreached`

```
error[action_unreached]: a request does not reach the action it expects
 --> tests/paid_order.test:4:8
  |
3 | ann GET /products
4 |     -> get_order ok
  |        ^^^^^^^^^ this path reaches `list_products`
  |
  = why: the build gives each path to one action: this step can only fail
  = help: write `-> list_products <status>`, one of its statuses: ok
```

## `status_never`

```
error[status_never]: a step expects a status the action never answers
 --> tests/paid_order.test:6:21
  |
5 | ann POST /orders/$order/cancel
6 |     -> cancel_order cancelled
  |                     ^^^^^^^^^ `cancel_order` does not answer `cancelled`
  |
  = why: a test that expects what cannot be answered can only fail
  = help: its statuses: ok, not_found, order_paid
```

## `worker_unknown`

```
error[worker_unknown]: a step ends a worker the project does not have
 --> tests/paid_order.test:5:1
  |
4 |     -> create_order ok
5 | charge $order ends threw
  | ^^^^^^ not a worker
  |
  = why: a worker is ended by its action's name
  = help: the project's workers: charge_payment
```

## `ending_never`

```
error[ending_never]: a step ends a worker as it never ends
 --> tests/paid_order.test:5:28
  |
4 |     -> create_order ok
5 | charge_payment $order ends cancel_order
  |                            ^^^^^^^^^^^^ `charge_payment` never names it
  |
  = why: a run can only name an action its own code names, or fail and be given to its `// failed` action
  = help: the actions it names: payment_charged; or `ends threw`, `ends timed out`, `ends no answer`, which run `payment_failed`
```

## `cron_unknown`

```
error[cron_unknown]: a step makes a cron late that the project does not have
 --> tests/paid_order.test:3:1
  |
2 |
3 | purge_codes runs 30s late
  | ^^^^^^^^^^^ not a cron
  |
  = why: a cron is named as its `// [cron]` line names it
  = help: the project's crons: purge_login_codes
```

## `late_range`

```
error[late_range]: a step makes a cron later than a server does
 --> tests/paid_order.test:3:24
  |
2 |
3 | purge_login_codes runs 10m late
  |                        ^^^ more than 5m
  |
  = why: a server holds a cron back by its interval at most, or by five minutes after a run that failed: a test of more shows what no server does
  = help: `purge_login_codes` is `// every 1m`: write at most `purge_login_codes runs 5m late`
```

## `value_unknown`

```
error[value_unknown]: a `$name` has no value here
 --> tests/paid_order.test:5:45
  |
4 |     -> create_order ok
5 | expect SELECT status FROM orders WHERE id = $ordr
  |                                             ^^^^^ nothing gave `$ordr` a value
  |
  = why: a new id is made by the request that first sends it: before that, no row and no worker can have it
  = help: send it in a request above, or take it from the database with `let ordr = SELECT ...`; the names with a value here: $order
```

## `value_known`

```
error[value_known]: a step gives a value to a `$name` that has one
 --> tests/paid_order.test:5:5
  |
4 |     -> create_order ok
5 | let order = SELECT id FROM orders
  |     ^^^^^ `$order` has a value already
  |
  = why: a name means one value from its first use to the end of the test
  = help: give this one another name
```

## `value_inside_text`

```
error[value_inside_text]: a `$name` is inside a text
 --> tests/paid_order.test:5:45
  |
4 |     -> create_order ok
5 | expect SELECT status FROM orders WHERE id = '$order'
  |                                             ^^^^^^^^ text, not the value of `$order`
  |
  = why: in data and in SQL a name is a whole value: here it would be sent as it is written
  = help: in SQL a value stands without quotes: `WHERE id = $order`
```

## `value_in_page_text`

```
error[value_in_page_text]: a page's text holds a `$name`
 --> tests/paid_order.test:7:11
  |
6 |     -> get_order ok
7 |     hides "Order $order"
  |           ^^^^^^^^^^^^^^ `$order` is not looked up here
  |
  = why: the text is looked for as it is written: `hides` would pass, whatever the page shows
  = help: write what the page says around it; what the app keeps is `expect SELECT ...`
```

## `sql_refused`

```
error[sql_refused]: a step's SQL does not run on the project's database
 --> tests/paid_order.test:3:15
  |
2 |
3 | expect SELECT stock FROM products
  |               ^^^^^ no such column: stock
  |
  = why: it is prepared against the project's migrations, by a handler's rules
  = help: schema.sql holds the tables as they are now
```

## `sql_parameter`

```
error[sql_parameter]: a step's SQL has a parameter that is not a `$name`
 --> tests/paid_order.test:3:8
  |
2 |
3 | expect SELECT status FROM orders WHERE id = ?
  |        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `?` has no value
  |
  = why: a parameter with no value is NULL to SQLite, and compares with nothing
  = help: a parameter is a `$name` of the test: `WHERE id = $lamp`
```

## `row_columns`

```
error[row_columns]: a row has more or fewer values than its SELECT
 --> tests/paid_order.test:4:8
  |
3 | expect SELECT name, inventory FROM products
4 |     -> Lamp
  |        ^^^^ 1 where the SELECT has 2
  |
  = why: a row is compared whole
  = help: write a value for each column, with commas between: text that holds a comma is in double quotes
```

## `rows_unordered`

```
error[rows_unordered]: several rows are expected in no order
 --> tests/paid_order.test:3:8
  |
2 |
3 | expect SELECT name FROM products
  |        ^^^^^^^^^^^^^^^^^^^^^^^^^ no ORDER BY
  |
  = why: SQLite may return the rows of a query with no ORDER BY in any order
  = help: add `ORDER BY` with a column that tells the rows apart
```

## `time_backwards`

```
error[time_backwards]: a step sets the clock back
 --> tests/paid_order.test:4:1
  |
3 | after 1h
4 | at 2026-01-01 00:00
  | ^^^^^^^^^^^^^^^^^^^ before the time it is here
  |
  = why: time only passes, as for the server: only a test's first step sets where it begins
  = help: a test begins at 2026-01-01 00:00 unless its first step is `at ...`; after that, write a later time, or `after 10m`
```

## `page_closed`

```
error[page_closed]: a step is on a page nobody opened
 --> tests/paid_order.test:3:1
  |
2 |
3 | ann sees
  | ^^^ `ann` has no page open
  |
  = why: a press, a text typed and a look are a person's on the page they have open
  = help: a person opens one first, and it stays open: `ann opens /orders`. `ann GET /orders` reads a page once and keeps none
```

## `hides_unshown`

```
error[hides_unshown]: a `hides` looks for a text no test shows
 --> tests/paid_order.test:7:11
  |
6 |     -> cancel_order order_paid
7 |     hides "Cancled"
  |           ^^^^^^^^^ no test shows this
  |
  = why: misspelt, the text is on no page, and the test would pass whatever the page says
  = help: correct the text if it is misspelt. If it is right, write `shows "Cancled"` at a step whose page says it, in this test or in another file of tests/: all of them are read, those this run does not play too. If only a mistake would put it on a page, no step can show it: say with `shows` what the page says instead
```

The `shows` may be in any test of `tests/`, or in a list of steps that a test plays, and may show more than the text: `shows "Cancelled on Friday"` is enough for `hides "Cancelled"`. A test run by its name is held to the same: the others are read for their `shows`, and not played. In a copy of the project with only some of its tests, those are all there are.

## `hides_unmatched`

```
error[hides_unmatched]: a `hides` looks for an element no test shows
  --> tests/paid_order.test:12:11
   |
11 |     -> get_order ok
12 |     hides #cancle
   |           ^^^^^^^ no test shows this element
   |
   = why: misspelt, the selector matches nothing on any page, and the test would pass whatever the page has
   = help: correct the selector if it is misspelt. If it is right, write `shows #cancle` at a step whose page has it, in this test or in another file of tests/: all of them are read, those this run does not play too. A selector is compared as it is written, its spaces and the names of its `$names` aside: `button[disabled]` is not `button:disabled`
```

As for a text, the `shows` may be in any test or played list. `hides #cancel "Cancel"` needs a `shows` of `#cancel` with a text that says "Cancel": the element shown with another text, or the text shown elsewhere, is not enough.

## `from_unknown`

```
error[from_unknown]: a test begins from kept rows there are not
 --> tests/paid_order.test:3:6
  |
2 |
3 | from kept/0001_frist_orders.sql
  |      ^^^^^^^^^^^^^^^^^^^^^^^^^^ there is no tests/kept/0001_frist_orders.sql
  |
  = why: a test that began from nothing instead would pass for another reason
  = help: write it from a test that makes the rows, on the code of that day: `kissly check --keep=tests/kept/0001_frist_orders.sql tests/<a test>.test`. With that code gone, write its INSERTs by hand, as the tables were after migration 0001_initial.sql
```

## `from_migration`

```
error[from_migration]: kept rows are of a migration the project does not have
 --> tests/paid_order.test:3:11
  |
2 |
3 | from kept/0003_first_orders.sql
  |           ^^^^ the newest migration is 0002_order_terms.sql
  |
  = why: the rows are put in after the migration their file is numbered by, and the later ones then run on them, as on your real database
  = help: number the file by the migration its rows were made under, 0002 at most: `from kept/0002_...sql`
```

The number is the newest migration there was when the rows were kept, and not the newest there is now.

## `kept_statement`

```
error[kept_statement]: a file of kept rows holds what is no row
 --> tests/kept/0001_first_orders.sql:2:1
  |
1 | INSERT INTO orders (rowid, id, status) VALUES (1, '5f0c', 'pending');
2 | UPDATE orders SET status = 'paid';
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ not an INSERT
  |
  = why: it holds rows as they were, each an INSERT of values written out, so that the same file gives the same rows on every run
  = help: write each row as one statement, every value written out: `INSERT INTO bookings (id, paid_cents) VALUES ('5f0c', 8000);`. Or have it written from a test: `kissly check --keep=tests/kept/0001_first_orders.sql tests/<a test>.test`
```

Also refused: a function (`random()`, `datetime('now')`), a `SELECT`, a `?`, and a column left out whose default is the clock. No trigger runs when the rows are put in: the file holds what the triggers of its day wrote.

## `kept_row`

```
error[kept_row]: a kept row is not one the tables of its day take
 --> tests/kept/0001_first_orders.sql:2:1
  |
1 | INSERT INTO orders (rowid, id, status) VALUES (1, '5f0c', 'pending');
2 | INSERT INTO orders (rowid, id, status, terms) VALUES (2, '77ab', 'paid', 1);
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ table orders has no column named terms
  |
  = why: the rows are put into the tables as the file's migration left them, under the rules of that day: a row those refuse was never there
  = help: write the row as the tables took it after migrations/0001_initial.sql, or number the file by the migration its rows are of
```

A `CHECK`, a `NOT NULL`, a `UNIQUE` and a `REFERENCES` of that day refuse a row in the same way. A later migration that fails on the rows is no mistake of the file: the test fails, and names the migration.
