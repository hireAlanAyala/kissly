# An application in parts

How an application of some size is cut into actions, workers and crons,
with one whole example.

A shop mends bicycles. A customer says what is broken, the shop names a
price, the customer pays by card, and gets a mail when the bicycle is
ready. The people who work there sign in like everybody else.

## The parts

| Somebody opens a page | |
|---|---|
| `show_repairs`, `show_repair` | The customer's own repairs, and one of them |
| `show_bench` | Every open repair, for the people who work there |

| Somebody does something | |
|---|---|
| `request_code`, `sign_in`, `sign_out` | |
| `ask_repair`, `pay_repair` | The customer |
| `name_price`, `finish_repair` | The shop |

| Somebody outside is asked | Ends in |
|---|---|
| Worker `charge_card` | `repair_paid`, `card_refused`, or `charge_unknown` when no answer came |
| Worker `send_mail` | `mail_sent`, or `mail_failed` |

| Something is owed | |
|---|---|
| Cron `send_mails`, four times a minute | Gives the mails that are due to `send_mail` |
| Cron `ask_again`, every minute | Gives the charges that are not known to `charge_card`, with the same key |

That is 15 actions, 2 workers and 2 crons, each in a file of its own
name. What several of them use, such as the words for a status or the
longest text allowed, is a plain function or constant in `src/lib/`.

## Where to cut

- **One thing a person does is one action.** Do not make one
  `change_repair` that is told in its data what to do. Each of these has
  its own refusals, its own words and its own tests, and `audit.txt` then
  says which of them may do what.
- **A page is an action too, and only reads.** Mark it `// live`. Then
  `pay_repair` says "Your payment is being taken", and neither it nor
  `repair_paid` has to know which pages show the repair.
- **A worker is one call to somebody outside**, and decides nothing. What
  came of the call is an action for each way it can end.
- **Somebody waits for it: ask for the worker in the action.**
  `pay_repair` does. **Nobody waits, or it must be tried until it works:
  write a row, and let a cron ask.** `finish_repair` writes a mail that is
  `due`. It works while the mail service is down, and `mail_failed` only
  has to make the row `due` again.
- **One cron for each kind of work that is owed.** One that did both would
  stop the charges when the mails cannot go out.
- **Each thing that changes over time is a column with a list of values.**
  The repair is `asked`, `priced`, `paid`, `ready`. Its charge is
  `none`, `asking`, `unknown`, `refused`, `paid`: another column, as a
  charge can be refused while the repair stays `priced`.

## One piece from end to end

1. `pay_repair` checks that the repair is this customer's, has a price and
   is not being paid. It writes `asking` and a new key in the row, and asks
   for `charge_card`.
2. No answer comes. `charge_unknown` writes `unknown`. The customer's page
   says so, and `pay_repair` now refuses: the money may have been taken.
3. Within a minute or so `ask_again` finds the row, and asks for
   `charge_card` with the key in it
   ([the code of such a cron](workers.md#still-wanted-ask-again-with-the-same-key)).
4. The card company knows the key and answers with the charge it has.
   `repair_paid` writes `paid`, and the page shows it.

Every step begins from what is in the row, so it does not matter which
process stopped, or when.
