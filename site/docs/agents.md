# Working with agents

**An agent pays to remember, every turn.** Each turn sends the whole conversation to the model again. So a long session costs more per step than a short one, whatever the step is.

## Let long commands wait alone

Waiting is free. **Looking in on a long command is what costs.**

The model's provider keeps your conversation in a cache, and reading it from there is cheap. But the cache expires: with Claude, [after 5 minutes by default](https://platform.claude.com/docs/en/build-with-claude/prompt-caching). Others keep it longer, like [OpenAI's newest models, for half an hour](https://developers.openai.com/api/docs/guides/prompt-caching), but they all let it go. An agent that looks in after that pays for its whole conversation again, just to read "still running".

It adds up fast. One of our own agents looked in on a long test run like this. In under an hour it paid for its whole conversation six times, about 300,000 tokens each.

So tell your agent:

- **Run it in the background, and stop.** Let the end of the command wake you. No sleeping, no looking in.
- **Put everything into one run**, which stops at the first failure.
- **Read only the end of what it printed.** Search the rest when you need it.
- **Run the quick check first**, and the long one once, last.

```sh
(kissly check && kissly benchmark) > run.log 2>&1
echo "exit code $?"
tail -20 run.log
```

Ask for the exit code, as above. Without it, `tail` can hide a failure.

## Keep sessions short

- **One task, one session.** When it's done, write down what the next one needs, in 40 lines or fewer, and start fresh.
- **Give a question to a new agent.** It reads what it needs, answers and ends. Your long session only carries the answer.
- **Search before you open a file.** Everything an agent reads stays in the conversation, and is sent again each turn.

## What Kissly does for agents

- **Every new app has an `AGENTS.md`.** It says how to build on Kissly, and which page of the guide to open when.
- **The guide is inside the app**, so the agent reads the version you have.
- **Errors say what to write.** Most are fixed without opening the docs.
- **A failure can be played back.** The agent runs the same request again instead of guessing what happened.
