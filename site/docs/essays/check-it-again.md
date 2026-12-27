# Check it again

One of the first things we learn is not to repeat ourselves. You see the same line twice, so you move it into one place. The code gets shorter. It feels like good work.

It feels like that every time. And a few years later, nobody can say what the code does.

## The tidy-up

Say you run a music studio, and nobody may hold more than three bookings. You check that when someone books a room. You check it again when someone takes a spot from the waiting list.

It's the same line in two files, so somebody tidies it into a helper called `canBook()`.

Everything still works. But open either file now and ask what it refuses. It no longer says. The answer is in another file, and that file calls two more.

## The helper grows

A month later the waiting list needs an exception, so the helper gets a flag. Then it gets another. Soon nobody can change the rule for one without wondering what it does to the other.

They were always two decisions. They only looked like one.

## So write it again

Repeated code is easy to read, easy to change and easy to delete. The wrong abstraction is none of those.

For the rules your business runs on, repeating is also safer. Check it where the customer asks. Check it where the row is saved. Check it when the money moves. A mistake now has to get past all three.

## Facts once, checks often

One thing should never be written twice: a fact. The number three lives in one place, because [two copies of a fact](#two-copies-of-the-truth) will disagree.

A check isn't a copy of a fact. It's a question about one. Ask it everywhere a wrong answer would hurt.

## What's scarce now

Typing was never the hard part, and now an agent does it. It writes the extra check in seconds, and a test tells you if one is missing.

What's scarce is a person who can open one file, read it top to bottom, and say: yes, that's our rule.

*Dan Abramov made this case for all code in [The WET Codebase](https://overreacted.io/the-wet-codebase/).*
