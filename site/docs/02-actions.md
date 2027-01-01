# Actions

An action is one thing a user can do, like adding a todo.

If you've used other frameworks, it's an API route: a request comes in, and an answer goes back.

You give each action a name that starts with a dot, like `.add_todo`. It's like naming a variable: call it anything you want.

An action is made of four small functions, called phases. You mark each one with a comment that names its phase and its action:

```text
// [handle] .add_todo
   ───┬──── ────┬────
      │         └── the action
      └── the phase
```

Here's a whole action at a glance:

<!--CODE actions_glance-->

The shared name, `.add_todo`, chains the four functions together. Call it anything you like. The function names don't matter.

## Phases

Every action moves through four phases. Each phase may do only certain things, so side effects happen only where they're safe.

**1. Route:** takes in the user's input and names the action the other phases carry out.

<!--CODE actions_route-->

**2. Prefetch:** runs queries on the database to get the data the action needs.

<!--CODE actions_prefetch-->

**3. Handle:** makes the decision, the same way every time, from that data alone.

<!--CODE actions_handle-->

**4. Render:** controls what goes back to the user.

<!--CODE actions_render-->

!!! note "Notes"
    An action's phases can live in any file.
