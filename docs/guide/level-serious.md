# Level Serious: have it read, attack it, mend it

For a project whose level in `AGENTS.md` is `serious`. At `growing`, read
steps 2 and 3 only, for a part that takes money, signs people in or decides
who may do what, and do them once (`level-floor.md`).

First do everything in `level-growing.md`. Then, for each feature, the three
steps here.

What it is worth: attacks find what no test can, the rules nobody wrote. Of
29 faults that three attacks found in a booking application, 26 were such
rules. Readers find faults that tests pass over: of ten faults that came
with wanted changes to that application, no hidden test showed one, and a
reading agent showed them.

What it does not give: an end. The four attacks found 10, 10, 9 and 8
faults. Of the last three counts, 3, 6 and 5 were made by the mending
before. So "Mend it" below says to write a part again as a whole, and five
attacks may end with faults left. They are told to the person, never kept
quiet. What these steps cost was not measured apart. As a guess, plan for
as much work again as the feature took, and say to the person that it is a
guess.

| When | Do | It tells you |
|---|---|---|
| When the feature is whole | New agents that read it, one a part (step 1) | What is wrong in one part or between two, and which rule no test holds |
| Before you say it is done | A new agent that attacks it (step 2) | The rules nobody wrote |

Do not start an attack for each rule.

## 1. Have it read

When the feature is whole and `check` passes, start new agents that only read,
all at once, one for each part the feature touched:

- **Pages**: every `render`, the scripts and signals, what is shown after a
  write. Read `after-a-write.md`, `forms.md`, `action-order.md`.
- **Actions and tables**: `route`, `prefetch`, `handle`, SQL, `schema.sql`.
  Read `actions.md`, `rules.md`, and `changing-a-live-site.md` if tables changed.
- **Workers and crons**, with the actions they call. Read `workers.md`,
  `outside-services.md`, `cron.md`.
- **Practices and tests**: "How the code is written" in `AGENTS.md` against the code,
  and `RULES.md` against the tests. Which rule could be broken with no test
  noticing, and by which change?
- **Between the actions**, if two or more share data: a rule kept in one and
  not in another, data one changes and another decides by, steps each right
  alone and wrong in some order, a promise one makes and another breaks. Two
  of these readers where money or access is touched: they see different things.

> Report only what can go wrong for a person, or what will mislead the next
> person who changes this into a mistake: file, line, the steps, how sure you
> are. No taste, wording or formatting. At most ten, the worst first. If it is
> clean, say so. Change nothing.

Check each finding before you mend it. Go on with other work meanwhile, unless
the feature touches money or access. Skip this for a change of a few lines.

## 2. Attack it

When `check` passes, start a **new agent** that did not write the code.
Give it the request, `RULES.md`, the project and the guide, and nothing of
what you think of them. Do this for every feature. For a change of a few
lines, attack it yourself with the same list.

> Attack this application. Find business behaviour that would cost a
> customer or the owner money, time, privacy or trust: a rule that is
> wrong at an edge, missing, kept in one action and not in its sibling, or
> at odds with another rule; two people at once; a button pressed twice or
> late; an old page left open; an outside service that fails, answers late
> or never; a page that says something untrue or offers what is then
> refused. Make your own list of what must always be true before you read
> the tests.
>
> Prove each fault with a `.test` that states the right behaviour and
> fails. List what you could not prove apart. Do not change the
> application. Do not report style or missing features. Then write
> `COMPLAINTS.md`: each fault in a sentence or two, as the customer or the
> owner would say it, without naming the cause or the file.

## 3. Mend it

First look where the complaints point. When several land on the same part,
do not mend them one by one: write that part's rules again as a whole,
every state and what can happen in each, and build it to those. Mending
one by one opens new faults beside the old.

Give `COMPLAINTS.md`, not the failing tests, to a new agent, or mend it
yourself. For each complaint: find the cause, write the missing or wrong
rule in `RULES.md`, fix it in every action that needs it, and leave a test
you have seen fail without the fix. Then run the attacker's own tests.
Where one fails only because a rule changed on purpose, say so.

Attack again with another new agent, as mending makes faults of its own.
Stop when an attack finds nothing that costs money, access or trust, or
after five attacks. Then tell the person what is left.

From the second mending on, ask of each complaint first whether the last
mending made it. If it did, that part is written again as a whole, not
mended once more.

## Done means

- Everything `level-growing.md` asks at its end.
- The readers' findings are checked, and mended or answered.
- The last attack found nothing that costs money, access or trust, or it
  was the fifth.
- You told the person: the rules you added, what you assumed, what each
  attack found, what is left and what it could cost, and what is not tested.
