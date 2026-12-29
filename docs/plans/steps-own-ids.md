# Should a list of steps make its own ids?

**Not built, and not to be** (2026-12-29): the refusal stays, for the reason under
"The strongest argument against".

Today a list of steps (`tests/*.steps`) is refused when it uses a `$name`
that neither its line nor a `let` of its own gives. Proposed: such a name
is a new id, made for that one play of the list. Eight agents wrote tests
for one app with a sign-in by mail. Its list has five steps and needs an id
for the request that sends the code. Three of the eight wrote the list, and
each had to name that id in every test. Five wrote the sign-in out, again
and again.

**Before:** the test names an id it never uses.

```
ann plays sign_in {"ask": "$ann_ask", "email": "ann@mail.example"}
bob plays sign_in {"ask": "$bob_ask", "email": "bob@mail.example"}
```

**After:** the list is the same, and the test says what it is about.

```
ann plays sign_in {"email": "ann@mail.example"}
bob plays sign_in {"email": "bob@mail.example"}
```

## What it would mean

- In `they POST /sign-in/codes/$ask {...}`, `$ask` is an id of that play
  alone. Ann's and Bob's differ. The test cannot use it, as it cannot use a
  `let` of a list today. It is named as those are: `$ask_2` in a test that
  has an `$ask`.
- A value the line gives is used as today, so no line written now changes.
- Only a request makes an id, as in a test. A name first used in an
  `expect`, a `shows` or a worker's end is refused as today.

## What it breaks

- No test that passes today changes. A list that is refused today would
  play.
- The message "the line does not give `$email`" goes for names used in a
  request, which is nearly all of them.
- The guide's "the list sees only the values its line gives" is no longer
  the whole rule.

## The strongest argument against

A forgotten value would become an id without a word. Leave out `email`
and Ann asks for a code with an id as her address. The action refuses it,
and the failure shows inside the list, not at the line with the mistake.
Worse, where any text will do, a name say, every step holds, and the test
passes on data nobody meant. In a play of `votes_for`, a forgotten `$item`
is a new id too, and "that item does not exist" may be just what the test
expects. The refusal today finds each of these before anything runs, for
the price of one word on a line. The tool cannot tell an id that was meant
from one that was forgotten, because both stand in the same places.

## What we think

Keep the refusal. What the agents lacked was the list, not the shorter
line: the guide now points to lists where it speaks of signing in, and
shows an id given to one. If the next round still writes sign-ins out,
the better change is to let the list say which ids are its own. That needs
a word of the test language, so it is the owner's to decide.
