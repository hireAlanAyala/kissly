# Choosing the level: the question, and what to do with the answer

Read this when the level in `AGENTS.md` says `not chosen`, or its line is
gone. Write no code first. It makes no difference how small the task is, or
how much code is there already.

Ask the person this, in these words:

> **How careful should I be?** More care finds more mistakes before your users
> do, and costs more time and money.
>
> 1. **Sketch.** You're trying an idea. I build fast and test almost nothing.
>    Some things will break.
> 2. **Growing.** Real people use it. I write every rule down and test each one.
>    About half as much work again.
> 3. **Serious.** Money or people depend on it. Other agents also try to break
>    it, and I fix what they find. Often two to three times the work of a sketch.
>
> Money and logins always get extra care. You can change this whenever you like.

Then:

- **Write the answer** in the level's line in `AGENTS.md`, and as the first
  line of its history: the day, the level, who said it. Tell the person where
  the word is: they may change it there, or tell you to.
- **"You choose" is not an answer.** Say which one you would take and why,
  in one sentence, and wait for a yes.
- **If code is there already**, say in a sentence what you see first: how
  many actions, whether there is a `RULES.md`, how many tests. If the
  answer is above what you see, a catch-up is owed (`level-going-up.md`).
- **If nobody can be asked**, as in a run with no person in it: work as
  Growing, leave `not chosen`, and say so in the first line of your report.
  Growing, as a wrong guess downwards leaves money untested, and a wrong
  guess upwards spends the person's money on agents they did not ask for.

The two costs in the question are rough. "Half as much work again" is one
agent's own estimate of one build: rules and tests were 35% of its work. "Two
to three times" is not measured at all. If the person asks, say so.
