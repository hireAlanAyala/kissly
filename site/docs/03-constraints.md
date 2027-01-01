# Constraints

Here's `.add_todo` again. Each phase can do only one thing.

**Route** only reads the request.

<!--CODE constraints_route-->

**Prefetch** is the only phase that reads the database.

<!--CODE constraints_prefetch-->

**Handle** is the only phase that saves to the database. Everything it saves goes in together, or not at all.

<!--CODE constraints_handle-->

**Render** only builds the answer.

<!--CODE constraints_render-->

Kissly checks these limits when it builds, so code that breaks one never runs.

The result: every phase of an action is a pure function. Given the same input, it gives the same output and touches nothing else, so you can test each one on its own.

Kissly runs the side effects between the phases, and safely passes the data from one phase to the next. Programmers have chased this for decades, and until now it has been a discipline you had to keep by hand.

## What this allows

- **Exact playback:** Kissly keeps every phase's inputs and outputs, so any request can be played back exactly and inspected.
- **Testing without a database:** give the handle phase some rows and check what it decides.
- **Bug hunting at scale:** Kissly can run your code against simulated user inputs millions of times, because none of it touches the real world.
- **Checks before you run:** Kissly knows every query an action will make, so it can check them when it builds.
- **And more.**

## Why side effects spread

Here's a plain function that checks whether a todo is taken. It's pure and easy to test:

<!--CODE constraints_pure-->

Now say it has to look in the database itself:

<!--CODE constraints_spread-->

It's async now, it can fail, and it needs a connection. Every function that calls it has to change the same way, and so does every function that calls those. One side effect spreads to everything around it, until most of your code is hard to test or play back.

Every style of programming runs into this. Object-oriented code hides the side effect inside a method. Functional code wraps it in a type, and that type spreads the same way. Functional core, imperative shell and hexagonal architecture push it to the edges. None of them has figured out how to stop unsafe, hard-to-test side effect code from spreading.

Kissly gives side effects their own place, between the phases. Prefetch says what it needs and stays pure. Kissly runs the queries. Handle gets the rows and stays pure. Nothing on either side of a side effect has to change shape to use it.

And it isn't a habit you have to keep. Kissly refuses any code that crosses the line, so it holds for every action, whoever wrote it.
