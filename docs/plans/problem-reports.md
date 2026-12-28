# Problem reports: what an alpha user's Kissly tells us

The owner, 2026-12-28, for the private alpha: a mode "where we have data being
streamed to us as the service for issues and things that happen in development
and also in prod", as there will be a hosting platform to receive it.

No experiment of ours can show where a stranger gets stuck. This can.

## First: one failure, sent by hand

- [ ] A command that takes a failure's reference, shows the whole text that
  would be sent, and sends it after a yes. `tiger-web failures --export`
  already writes a failure to a file; what is new is the text a person can
  read, leaving out what they strike, and the sending. Its name and form are
  the owner's to choose.
- [ ] Until there is a service to receive it, it writes the file and says where
  to send it.

Before the first outside person.

## Then: streamed

| | Development | A live site |
|---|---|---|
| Turned on | asked when a project is made; the answer is required, neither is assumed | off until the owner of the site turns it on |
| Sent | build errors met (by name, and how long until it built), crashes inside Kissly, versions, times | Kissly's own faults: what broke, where in Kissly, how often |
| Never sent | code, file names, data, SQL | requests, rows, pages, addresses, cookies, anything of the site's customers |

After the first outside person, when the reports sent by hand have shown what is
worth streaming.

## What holds for both

- **It can be read.** What is sent is also written, as text, to a file on their
  machine. What is not in that file was not sent.
- **A list says what may be sent**, field by field. A field not on it is
  refused by a test; free text, such as an error's message, is not on it, as a
  message can hold a customer's data.
- **It never slows or stops an application.** It is bounded, and dropped when
  the service does not answer. The count of the dropped is sent later.
- **One setting turns it off**, named in the first question and in the guide.
- **Hosting a site gives no right to read its data.** The consent is the same
  there, and written terms come first. For a site with customers in Europe
  those terms need a lawyer.

## Open

- Whether a project has a random name of its own, so that two reports can be
  known to come from one place, and how it is thrown away.
- How long reports are kept.
- What receives them; it is part of the hosting platform and not of Kissly.
