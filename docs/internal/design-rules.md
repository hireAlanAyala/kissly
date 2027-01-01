# Design rules

How Kissly is designed, on one page. Read it before you propose anything a
developer will see. Each rule was ruled by the owner; the link has the
reasoning. A rule is changed by the owner, never by a change that needed it
to be otherwise.

What was tried, and what it said: [experiments](experiments.md).

## What we take on

1. **Take a decision away, or don't add it.** A setting, or a second way to
   do the same thing, needs a reason a business rule would recognise.
   [mission](mission.md)
2. **Business rules are the developer's.** We give them small tools to state
   and test a rule. We never say what an action should do, and never guess.
   [application rules](decision-application-rules.md)
3. **Safety and speed both hold.** A real loss of speed means the design is
   wrong. Look for the one without it. [throughput log](throughput-log.md)
4. **Prevent and detect. Recovery is a separate decision,** with its own
   cost. Never slow every save for a rare failure.
   [crash and the log](decision-wal-dispatch-crash.md)
5. **When the evidence is unclear, refuse.** Copy before you cut.
   [crash and the log](decision-wal-dispatch-crash.md)
6. **The browser is not held to the server's promises.** Stay close to plain
   HTML and JavaScript. No stores. [the client](client-heavy-pages.md)

## What a developer writes

7. **No hidden defaults.** A choice that matters is asked for, and the
   refusal gives the usual answers with one recommended.
   [start address](decision-start-address.md)
8. **One method, options as data.** Always the same arguments, empty ones
   too: `page.html(markup, {})`. [one call shape](decision-one-call-shape.md)
9. **Few tools that work together.** A new one must be much better than the
   best version written without it, and catch a real mistake. Otherwise
   write it down and wait. [new primitives](decision-new-primitives.md)
10. **A comment line states one plain fact:** an address, an interval, live.
    Anything richer is a language, and belongs in code.
    [rejected checks](decision-rejected-checks.md)
11. **What it reads like comes first.** The build may do the hard part.
    [handler API](decision-handler-api.md)
12. **Every language is equal.** Nothing is designed round one language or
    one editor. [languages](decision-multi-language-sidecar.md)
13. **What the server can do, the sidecar does not.** It runs the
    developer's code and little else. [adapter core](decision-adapter-core.md)

## What a developer is told

14. **Plain text.** No second format until something real needs it.
    [plain text](decision-plain-text.md)
15. **A refusal says what is wrong, where, why, and what to write instead.**
    [error messages](decision-error-messages.md)
16. **Speak only when certain.** A warning that is sometimes wrong teaches
    people to skip all of them. [rejected checks](decision-rejected-checks.md)
17. **One word for one thing,** from the list.
    [vocabulary](decision-vocabulary.md)
18. **Promise only what a test tries to break.** Where it does not hold yet,
    say so. [promises](promises.md)

## How our own code is written

19. **Repeat it, don't share it.** A shared calculation is fine. A shared
    decision is not. [repeat checks](decision-repeat-checks.md)
20. **Assert everything that must always hold.** An assert that never fires
    still says the rule and stops a wrong save.
    [grading tools](decision-grading-tools.md)
21. **Everything has a limit, and the reason stands beside the number.**
    [bounded work](decision-bounded-work.md)
22. **Start from TigerBeetle's code, and justify each difference.** Take
    their habits only where they do not rely on a person who read every
    line. [differences](decision-divergences.md)
23. **Rules, then code, then tests. Then break each rule** and see that a
    test notices. [grading tools](decision-grading-tools.md)
24. **Storage is cheap.** Cheaper than a failure nobody can explain.
    [failure record](decision-failure-record.md)
25. **A tool that helps us find bugs goes to the developer too.**
    [correctness tools](decision-correctness-tools.md)

## What we ask of types

26. **Types are welcome, and not needed.** The owner, 2027-01-01: "we put too much
    responsibility on types ... We take some of this responsibility and they can
    still type whatever they want but now they don't have to. We prefer asserts
    and tests because they reveal the intention better." That may feel unusual in
    some languages, and that is fine. So what the build, an assert or a test can
    hold is never left to a type alone.
