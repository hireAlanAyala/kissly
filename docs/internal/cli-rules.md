# The rules every command follows

Owner, 2027-01-02: "since there's gonna be so few just write a guide and assert and audit often".

People and agents both read what a command prints. An agent pays for its whole conversation at
every turn, and acts on what it reads without doubting it. So an answer has to be enough, and it
has to be true.

Four rules. When two of them pull apart, **silence never looks like good news** wins.

| Rule | Who holds it |
|---|---|
| 1. Silence never looks like good news | One test over every command |
| 2. One text, always the same | The same test |
| 3. Looking changes nothing | The same test |
| 4. One answer is enough to act on | This page, and a reader |

The examples show the shape. Their words are not any command's own.

## 1. Silence never looks like good news

- The verdict is the last line, and it is always there.
- The exit code says the same as the verdict. A failure never ends with 0.
- What was cut, skipped or not looked at is counted, each time.
- "Nothing found" says what was looked at.

```
Good   failed: 2 of 71 tests. 3 skipped: nothing they depend on changed
Bad    (ends with 1, and the last line is a test that passed)

Good   no failures, of 1,204 requests since 09:00
Bad    (prints nothing)
```

## 2. One text, always the same

- The same words in a terminal, in a pipe and in a file. Only colour and redrawing differ.
- The same code and data give the same text. A time, a seed or a port that has to change stands on
  a line of its own, so that the rest can be compared.
- No option for agents, and no looking whether one is there.
- An error has its name in brackets, and the name never changes (`decision-error-messages.md`).

```
Good   error[route_taken]: two actions answer GET /orders
Bad    error: conflict (a second wording of the same error, when piped)
```

## 3. Looking changes nothing

- A command looks, or it changes something. Its help says which.
- One that looks leaves the project and its data byte for byte as they were.
- One that changes something says what it changed, and where the old is.

```
Good   moved aside: data/shop.db to data/shop.db.before-restore
Bad    `failures` that deletes the old ones as it lists them
```

## 4. One answer is enough to act on

- What went wrong, where (file and line), and what to do about it.
- The first problem of each kind whole, the others of that kind on a line each. A line keeps what the
  page or the action answered: an agent mends from that.
- The next command is written out, ready to run.
- Nothing that helps nobody: no banner, no progress in a pipe, no list of what went well.

```
Good   error[test_failed]: tests/refund.test:14 expected ok, got already_refunded
         again: kissly check tests/refund.test
Bad    1 test failed. See the log for details
```

No program can judge this rule. A person, or an agent that has never seen the command, is given the
answer alone and asked what they would do next.

## How it is held

- **One list of commands**, each with what it does: looks, or changes. The test walks the list, so a new
  command is on it, or the test fails.
- **One function for the end of every command**: the verdict, the counts and the exit code. It asserts
  that they agree: no failure with 0, no verdict of success with a failure counted.
- **The test** runs each command on a project that is well and on one that is not. It compares the exit
  code with the last line; the text of two runs, in a terminal and in a pipe; and, for one that
  looks, every file of the project and its data before and after.
- **A reader**, for rule 4, when a command is added or its output changes. Not by the calendar.

Not built, and why: an SDK or a builder that a command has to go through. There are few commands, and it
could not judge rule 4. Look again at about 20 commands, or when other people add their own.
