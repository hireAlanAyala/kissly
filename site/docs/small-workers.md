# Small workers

**A worker carries. An action decides.**

An action can't wait. A worker can. Use one to charge a card, send an email or call an AI.

## Three parts

**Ask.** Save what you know, then start the worker.

<!--CODE small_workers_ask-->

**Carry.** Make the call and hand on the answer, whatever it is.

<!--CODE small_workers_carry-->

**Decide.** Read the answer in an action, where your tests can reach it.

<!--CODE small_workers_decide-->

## Keep the worker small

Your tests run your actions. They don't run your workers. An `if` in a worker is a rule nobody checks.

## When no answer comes

The worker threw, or ran out of time. Kissly runs `payment_unknown`.

**Unknown isn't declined.** The card may have been charged. To try again, send the same key.
