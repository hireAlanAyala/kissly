# What went wrong with the sign-in cookie

**Most of these faults are one fault: the cookie is a copy of who you are, and the browser holds it. The server can hand out a new one; it cannot take the old one back.** Look here before changing how people sign in. When another is found, add its line. The design and its reasons are in [decision-sessions](decision-sessions.md).

## Open

| What a person meets | Why | What is known |
|---|---|---|
| **Signing out does not end a copied cookie.** Whoever copied it before sees and changes that person's things for up to 30 days | A sign-out gives this browser a new cookie. Nothing is kept about the old one | In the guide. Only `session: { revoke: user }` ends it, and that signs the person out everywhere. Met again on 31 December 2026, in an application built from the guide: its author did not think of it. **Designed, not built: the server remembers sign-outs, as it remembers revokes, and a page costs no read** |
| A session that ends elsewhere, or by its 30 days, still shows at Back | The browser learns of it at its next request | Accepted |
| A page open in another tab stays after a sign-out | Only a `// live` page is told | Accepted |
| A request that waited its turn while its user was revoked still runs, and may sign in again | Who asks is settled once, when the request arrives | Was accepted; goes with the design above, which looks again when the turn comes |
| After a revoke, if the server's clock steps back by minutes, nobody can sign in until it has caught up | A new sign-in is stamped after the newest revoke, and a stamp over 60 seconds ahead of the clock is refused | Read in the code on 31 December 2026. Goes with the same design |
| A site's copy restored from before a revoke lets that cookie in again | The revokes are rows of the database | Open, in `docs/plans/todo.md` |
| The server's clock set back during a restart: a revoke soon after can miss a cookie, which then lives out its 30 days | The new process does not know the newest stamp the old one gave | Open. Only cookies stamped up to 60 seconds ahead of the new clock |
| Nobody can sign in over plain HTTP but on `localhost`, and not there in WebKitGTK | The cookie is `Secure`, and browsers refuse to keep it | In the guide |

## Mended

| What a person met | Why | Since |
|---|---|---|
| After signing out, Back showed the private page, whole | The browser keeps pages in two places of its own | 31 December: `Clear-Site-Data` when who is signed in changes, `Vary: Cookie` on pages |
| One browser could sign up only one account | The example used the browser's id as the person's | 25 December: an account has an id of its own |
| Another part of the same domain could set our cookie, and another site could send a signed-in person's save | The name was not matched whole, and nothing said where a request came from | The cookie is `__Host-` and `Secure`, and a save from another site is refused before any handler |
| A handler could read the key that signs every cookie | The project's processes were given the server's environment | 26 December: they start without it |
| A sign-in lost when its page failed after the save | The failure page carried no cookie | 11 December: it carries the change |
| A sign-in lasted for ever, and nobody could be signed out from elsewhere | The cookie had no time in it | 11 December: 30 days, and `revoke` |
| Requests with no cookie used up the room of everybody's uploads | Each counted as a new visitor | 29 December: strangers share a part of their own |

## What was settled on 31 December 2026, and is not built

**The cookie only says who you are. Whether you are still signed in is the server's to say, and what you may do is a row of the application's.** So sign-out can be mended without touching the cookie.

- The server remembers sign-outs, by browser, as it remembers revokes, by user. A copied cookie ends with the one it was copied from. A page costs no read, nobody is signed out by the upgrade, and a handler does not change.
- Who asks is looked at again when an action takes its turn to save.
- The server does not keep a list of who is signed in. It would cost a write for each sign-in, a new cookie, and a read or much memory for each page. What it would add is a list of a person's devices.

## What may ask more of it one day

| Need | Today | The way out |
|---|---|---|
| The key that signs has to change | Everybody is signed out, and every browser is a new visitor | A planned change: the old key is good for 30 more days. After a leak: everybody is signed out. Suggested as part of the sign-out work |
| One more field in the cookie | A cookie of another length is refused: everybody is signed out | The old form is read for 30 days more |
| A shorter or longer sign-in than 30 days | Shorter: a row of the application's. Longer: not possible | Shorter: settled, the developer writes it (`../plans/sign-out.md`). Longer: possible later |
| A list of devices, and ending one | An application can keep a row at each sign-in, but cannot end just one | Small, once sign-outs are remembered by browser |
| A phone's application, a key for a program | The cookie is for browsers | Settled: a phone carries the same cookie, and a program's key is a row of the application's (`../plans/sign-out.md`) |
| A backup is restored | Later sign-outs are forgotten | A new key, offered in the steps of a restore |
| Several servers at once | Not possible: remembering in memory rests on one server that makes every change | The same holds for all of Kissly |

## What to ask of a change here

1. Somebody has yesterday's cookie. What can they still do?
2. The person presses Back, or has a second tab open. What do they see?
3. One browser, two accounts, one after the other. Does anything of the first remain?
4. The save happened and the page failed. Is the person signed in or not?
5. Which browsers was it tried in? Chromium and Firefox run in the gates; Safari and phones were never tried.
