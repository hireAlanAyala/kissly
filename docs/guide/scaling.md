# When one server is not enough

Most sites never need this page. One server answers thousands of requests
a second, and a site that is slow is usually waiting for one query or one
handler: [find which](build-dev-deploy.md#when-a-page-is-slow) first.

## What one server does

The server runs on one core of the machine, and your handlers on a
second. With one core they take turns on it and answer less than half as
much: on a rented server, nine pages to one save, 13,000 requests a second
where two cores answered 31,000. A third and more help only if you have
[workers](workers.md): each worker process runs one worker at a time
(`--workers`).

On a fast desktop machine the example shop answered between 14,000 and
84,000 requests a second: the most for a page of one row, the least for an
order that is saved. A small rented server does less. Changes are made
[one at a time](what-is-taken-care-of.md#races), so what limits a busy
site first is how many it saves, not how many pages it shows.

What a site needs is less than it seems. Pages of 5KB, sent at 50MB a
second, are 10,000 pages a second, or 864 million a day.

## More than one server

Divide the site, so that each part has a server and a database of its own.
Each part is a whole site: its folder, its port, its unit, its backup
([Putting a site on the internet](on-the-internet.md)).

**Divide by customer.** Each customer's rows are in one part, and no page
needs two. It suits a product that companies sign up for. Give each part a
name, and the proxy sends each name to its server:

```
north.example.com {
    reverse_proxy 127.0.0.1:3000
}

south.example.com {
    reverse_proxy 127.0.0.1:3001
}
```

A person is signed in on one name only: the cookie is not sent to another.

Not possible today:

- **Taking turns** (round robin) between servers. Each has its own
  database, so a person would see their order on one page and not on the
  next.
- **Two servers on one database.** The second is refused.
- **A copy that answers reads**, or takes over when the first is lost. The
  server has none. A tool that copies the database as it changes and keeps a
  table of its own in it (Litestream does) stops your site at its next
  start: the tables are not as your migrations left them. Use
  [`backup`](build-dev-deploy.md#backups).

Dividing costs you: more than one database to change and back up, and no
page that shows all customers at once. Do it when a measurement says so.
