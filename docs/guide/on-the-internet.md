# Putting a site on the internet

You have an application that works under `tiger-web dev`. This page puts
it on a small Linux server of your own, where it starts by itself, is
served over https, is backed up every night and can be updated.

What you end up with:

| Where | What |
|---|---|
| `/srv/shop/releases/1`, `2`, ... | The built project, one folder for each version |
| `/srv/shop/current` | A link to the version that runs |
| `/var/lib/shop` | The site's data. No update touches this folder |
| `/etc/shop.conf` | The secret key |
| `/mnt/backups` | The backups, on another disk |

systemd keeps the site running. A proxy, Caddy here, stands in front of
it and speaks https to browsers. `shop` and `example.com` stand for your
names.

## What you need

- **A Linux server with systemd and Node 22**, not Alpine. It has to be
  of the same kind of processor as the machine you build on, since
  `node_modules` holds programs for that one. The rest of what it must
  have: [Deploy](build-dev-deploy.md#deploy).
- **Node where a service finds it**, as `/usr/local/bin/node` or
  `/usr/bin/node`. One installed by a version manager is in your own home
  folder, and the service has neither your `PATH` nor a look into it.
  `apt install nodejs` gives 18 on Ubuntu 24.04 and 20 on Debian 13, which
  are too old: [Node.js](build-dev-deploy.md#nodejs) has the commands. With
  an old one the server refuses to start, and names the version.
- **Two processor cores.** The server and your handlers are two
  processes that work at the same time. With one core they take turns:
  on a rented server we measured about 13,000 requests a second, and on
  two about 31,000.
- **Memory.** The small project `tiger-web new` makes took about a fifth
  of a gigabyte. A project with [workers](workers.md) runs six more Node
  processes, unless `--workers` says otherwise, and they take more than
  that again.
- **Caddy, from its makers**, by the commands for your system on
  [their page](https://caddyserver.com/docs/install), and not your
  system's own package. Ubuntu 24.04 has version 2.6.2: when the server
  had crashed and was starting again, it answered most of the saves it was
  holding with an empty error page. Version 2.11.9 lost none of those.
- **`sqlite3`**, to look into a backup: `sudo apt install sqlite3`.
- **A name** (`example.com`) that points to the server's address.

Build on your own machine or in CI, not on the server: the build needs
about 1.2 GB of memory, several times what the site does.

**The firewall first.** Some providers' machines come with one on, and then
nobody reaches the site, and Caddy gets no certificate. With `ufw`:

```
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443
sudo ufw enable
```

## 1. Build it, and copy it

In a clean copy of the project (a new `git clone`), on the building
machine:

```
tiger-web build
tar -czf shop-1.tar.gz .tigerweb package.json package-lock.json src tigerweb node_modules
scp shop-1.tar.gz example.com:
```

On the server, once, make a user that runs the site and owns nothing but
its data:

```
sudo useradd -r -M -s /usr/sbin/nologin shop
sudo install -d /srv/shop/releases
sudo install -d -m 700 -o shop -g shop /var/lib/shop
```

Then unpack the version, and point `current` at it:

```
sudo install -d /srv/shop/releases/1
sudo tar -xzf shop-1.tar.gz -C /srv/shop/releases/1 -o
sudo ln -sfn releases/1 /srv/shop/current
```

The site only reads this folder, so it does not have to own it.

## 2. Make the database, once

```
cd /srv/shop/current
sudo -u shop ./tigerweb/bin/tiger-web create --data=/var/lib/shop
```

A start never makes one, so a disk that is not mounted cannot become a
new, empty site. Which folders are refused, and why:
[Run the built server](build-dev-deploy.md#run-the-built-server).

## 3. The secret key

The key signs the cookies that say who is signed in. Whoever has it can
sign in as anyone.

```
sudo install -m 600 /dev/null /etc/shop.conf
echo "SECRET_KEY=$(openssl rand -hex 16)" | sudo tee /etc/shop.conf > /dev/null
```

- Without a key the server does not start, nor with the one of
  `tiger-web dev`, which everybody can read in our source.
- Keep a copy where you keep your passwords, not in the project. A server
  with another key signs everyone out.
- What your workers need, such as the key of a payment service, goes in
  this file too, one `NAME=value` on a line. Your handlers and workers see
  those, and never `SECRET_KEY`.

## 4. Run it with systemd

`/etc/systemd/system/shop.service`:

```
[Unit]
Description=The shop
After=network.target
RequiresMountsFor=/var/lib/shop
StartLimitIntervalSec=0

[Service]
User=shop
WorkingDirectory=/srv/shop/current
EnvironmentFile=/etc/shop.conf
ExecStart=/srv/shop/current/tigerweb/bin/tiger-web start --address=127.0.0.1 --port=3000 --data=/var/lib/shop
Restart=always
RestartSec=2
KillMode=mixed
TimeoutStopSec=infinity
OOMPolicy=continue
NoNewPrivileges=yes
ProtectSystem=full
ProtectHome=yes

[Install]
WantedBy=multi-user.target
```

```
sudo systemctl daemon-reload
sudo systemctl enable shop
sudo systemctl start shop
curl -sS --retry 5 --retry-connrefused http://127.0.0.1:3000/
```

`enable` is what starts it after a reboot. The last command shows your
page. It may wait a second for it: whoever asks while your handlers load is
held until they are ready. It tries again for as long as nothing listens
yet. If it ends with an error, the log says
why ([below](#when-something-is-wrong)).

What is not obvious in it:

| Line | Why |
|---|---|
| `WorkingDirectory` | The project's folder: the server starts your handlers from it, and reads `.tigerweb` there. In another folder it refuses to start |
| `Restart=always`, `StartLimitIntervalSec=0` | A server that ended is started again, however often. By default systemd gives up after a few quick tries |
| `KillMode=mixed` | A stop is told to the server alone, which ends its own processes |
| `TimeoutStopSec=infinity` | A stop takes 5 seconds at most ([Stopping it](build-dev-deploy.md)). But when the database was deleted under the running server, it holds the only copy and is writing it out ([more](build-dev-deploy.md#when-the-database-is-taken-away-under-a-running-server)): it must not be killed then |
| `OOMPolicy=continue` | When the machine is out of memory and ends one Node process, the server starts that one again, and the site stays up |

### Which options to give

`--address`, `--data` and the key are always yours to say: a start without
one of them is refused. So is a start without `--pack` of a project with
files. The rest has a value when you leave it out, and the server says each
as it starts:

| Left out | It is | For a real site |
|---|---|---|
| `--port` | 3000 | Keep it. A second site on the machine needs another, and one port is one server's whatever its address |
| `--log` | `info`: warnings, errors, and what the server does | Keep it. It says how the server was started and which migrations it applied, and has no line for each page. `warn` leaves only what is wrong |
| `failures_max`, in `.tigerweb` | 256 failures, which take 130 MB of the disk from the first start | Keep it. Each more takes half a megabyte. Raise it when a failure is written over before you have looked at it |
| `--failures` | `failures`: why each failed, and not what the user sent | Keep it, unless you may store that. With `inputs` you can [replay](failures.md#replay-run-your-handlers-again-on-a-recorded-request) a failure on your own machine, which finds most bugs at once. But whatever people typed is then in one more file, passwords too |
| `--workers` | 6 processes, of about 55 MB each, in a project that has [workers](workers.md) | Keep it. Fewer on a machine with 1 GB. More, up to 16, when the log says that a worker's runs have to wait |
| `--pack`, in a project with [files](files.md) | Refused: where people's files go is yours to say. In a project without files, nothing | Give a bucket, private and of this site alone: [Where files are kept](files.md#where-files-are-kept). With `--development` files go in a folder beside the database, which no backup has |
| `--pack-hour-site`, `--pack-hour-person`, `--pack-hour-strangers`, in a project with files | Refused: how much may be added in an hour bounds your bill, and is yours to say | Begin with the recommended `1GiB`, `256MiB` and `512MiB`, which `create` prints: [How much may be added in an hour](files.md#how-much-may-be-added-in-an-hour) |
| `--trace` | Nothing is traced | Keep it. When a page is slow, [trace the running server](build-dev-deploy.md#when-a-page-is-slow) |
| The two sockets in `/tmp` | `tiger_web_sidecar_3000.sock` for your handlers' processes, `tiger_web_admin_3000.sock` for `tiger-web trace` | Nothing to do. They are named by the port, and only the user who runs the site can use them. With `PrivateTmp=yes` in the unit, `trace` does not find its own |

**Never on a server that people reach:** `--development` shows them what
your code threw, and takes an empty folder for a new site.
`--failures=calls` keeps everything everybody sends. Both are for
`tiger-web dev`.

### Which address

`--address` says who can reach the server without the proxy, and so without
https. A start without it is refused.

| Your setup | Give | Why |
|---|---|---|
| The proxy on the same machine, as on this page. **What we recommend** | `--address=127.0.0.1` | Only programs of this machine reach the server. No firewall rule is needed for it |
| The server in a container | `--address=0.0.0.0` | Inside a container, 127.0.0.1 is the container alone. The published port says who reaches it: [In a container](build-dev-deploy.md#in-a-container) |
| The proxy on another machine | The server's private address, such as `--address=10.0.0.5` | The proxy reaches it over your private network, and the internet does not. `0.0.0.0` would open it to both |

## 5. https, with Caddy in front

`/etc/caddy/Caddyfile`:

```
example.com {
    encode
    reverse_proxy 127.0.0.1:3000 {
        lb_try_duration 10s
    }
}
```

```
sudo systemctl reload caddy
```

Caddy gets the certificate and renews it by itself. `lb_try_duration`
makes a visitor who comes while the site restarts wait a moment; without
it, they get an empty error page.

**Nobody reaches port 3000 from outside**, since the server listens on
127.0.0.1. Look from another machine: `curl http://example.com:3000/` must
get no answer. The [firewall](#what-you-need) is still a good idea, for
whatever else runs on the machine.

**https is not a choice.** Over plain http a browser does not keep the
cookie, so nobody can sign in.

### If you use another proxy

| It must | Otherwise |
|---|---|
| speak HTTP/1.1 to the server (nginx: `proxy_http_version 1.1;`) | No page is live. Each asks again now and then |
| pass each part of an answer on at once, and not collect it (Caddy: no `response_buffers`) | A live page shows nothing new |
| leave a quiet connection open for longer than 30 seconds, counted from the last byte | Live pages are cut again and again: the server writes to each at least that often |
| pass the `Host` header on as it came (nginx: `proxy_set_header Host $http_host;`) | Older browsers cannot save anything |
| allow a body as large as your `body_max` | It answers in the server's place, with a page of its own. The server's says what the limit is |
| not store answers of its own accord | One person's page is shown to another |

This holds for what stands in front of the proxy too, such as a load
balancer or a CDN. The measurements, and what the proxy takes off the
server: [A proxy in front](build-dev-deploy.md#a-proxy-in-front).

**The server sees only the proxy's address**, and reads no header about
the visitor's. Your handlers are not given one. So limits by address, and
a log of who asked for what, are the proxy's to do (Caddy: `log`).

## 6. Back it up, and try the backup

**A backup you have not put back once is a hope.** Do both parts today.

### Every night

`/usr/local/bin/shop-backup`:

```
#!/bin/sh
set -eu
cd /srv/shop/current
./tigerweb/bin/tiger-web backup --data=/var/lib/shop "/mnt/backups/shop-$(date -u +%Y-%m-%d-%H%M%S).db"
find /mnt/backups -name 'shop-*.db' -mtime +30 -delete
```

It keeps a month, and deletes nothing on a night when the backup failed.

`/etc/systemd/system/shop-backup.service`:

```
[Unit]
Description=A backup of the shop
RequiresMountsFor=/var/lib/shop /mnt/backups

[Service]
Type=oneshot
User=shop
ExecStart=/usr/local/bin/shop-backup
```

`/etc/systemd/system/shop-backup.timer`:

```
[Unit]
Description=A backup of the shop, every night

[Timer]
OnCalendar=*-*-* 03:00:00
Persistent=true

[Install]
WantedBy=timers.target
```

```
sudo chmod 755 /usr/local/bin/shop-backup
sudo install -d -m 700 -o shop -g shop /mnt/backups
sudo systemctl daemon-reload
sudo systemctl enable shop-backup.timer
sudo systemctl start shop-backup.timer
sudo systemctl start shop-backup.service
sudo ls -l /mnt/backups
```

The site goes on while it runs. A backup is one file with everything that
was saved when it was made. It does not hold the failure record or
`/etc/shop.conf`.

**Copy the folder to another machine as well**, every night. A disk beside
the site's is lost with the machine.

### Try it

Put it into a folder of its own, beside the running site, and look at
your rows:

```
cd /srv/shop/current
sudo install -d -m 700 -o shop -g shop /var/lib/shop-try
sudo -u shop ./tigerweb/bin/tiger-web restore --data=/var/lib/shop-try /mnt/backups/shop-2026-12-27-030000.db
sudo -u shop sqlite3 /var/lib/shop-try/tiger_web.db 'SELECT count(*) FROM items'
```

### Put it back for real

```
cd /srv/shop/current
sudo systemctl stop shop
sudo -u shop ./tigerweb/bin/tiger-web restore --data=/var/lib/shop /mnt/backups/shop-2026-12-27-030000.db
sudo systemctl start shop
```

What was saved after the backup is not in the site any more. It is not
deleted: `restore` moves the old data into a folder beside the new. What
else to know of a site that comes back: [Backups](build-dev-deploy.md#backups).

**On a new machine**, do steps 1 to 5 of this page with the version that
made the backup, or a newer one. In step 2, give `restore` in the place of
`create`. In step 3, use the key you kept. A backup you copied into your
own home folder is closed to the user `shop`: put it where the site reads
it first.

```
sudo install -d -m 700 -o shop -g shop /mnt/backups
sudo install -m 600 -o shop -g shop last.db /mnt/backups/
cd /srv/shop/current
sudo -u shop ./tigerweb/bin/tiger-web restore --data=/var/lib/shop /mnt/backups/last.db
```

**Never copy, move or delete a single file in `/var/lib/shop`.** What was
saved can be in any of them, and a copy made by hand of a running site is
often damaged. Use the two commands.

## 7. Update it

Build and unpack the new version as in step 1, into `releases/2`. Then:

```
sudo systemctl start shop-backup.service
sudo ln -sfn releases/2 /srv/shop/current
sudo systemctl restart shop
sudo journalctl -u shop -n 40
```

The running site does not notice the new folder or the changed link. Only
the restart takes the new version. It loads your handlers, then applies the [migrations](where-a-rule-goes.md#changing-the-tables)
the database lacks before it answers anybody, and says each in the log. A
long migration is a long wait: try it on last night's backup first, in a
folder of its own.

**What people notice:**

- **A second or two of waiting**, longer if there is a migration. A request
  that comes while your handlers load is held, and gets its page.
- **What was saved stays saved, and who was signed in stays signed in.** A
  request that was being answered in that moment gets its answer: the
  old server finishes what it holds, for at most 5 seconds, while Caddy
  holds whoever comes next for the new one. Only a request whose handler
  takes longer than that is cut off, and may or may not have been saved.
- **Live pages come back by themselves**, with the new version's content.
- **Some open pages say "This page is out of date. Nothing was changed.
  Reload to continue."** at the next press of a button: those from before
  a change to the scripts in your pages. After a change to anything else,
  open pages go on working.
- **A worker that was running is not run again.** Its failure action runs,
  with `"no_answer"` ([why](workers.md#no-automatic-retries-and-what-a-restart-does)).
  If your workers take payments, update in a quiet hour.

### Go back

**A start that failed changed nothing**, also when it was the migration that
failed: the log says "rolled back whole", and no backup is needed. When the
new version did not start (the log ends with an `error:`, and the site is
down), point the link at the old one:

```
sudo ln -sfn releases/1 /srv/shop/current
sudo systemctl restart shop
```

The server applies migrations last, when everything else it needs is
there and your handlers have loaded, so the old version finds the data as
it left it. One exception: of two new migrations, the first stays when
the second fails. Ship a migration you are unsure of alone.

A restore is needed only to go back from a version that ran, and only if
it had a migration: the old version refuses the changed database. Stop
the site, change the link, [restore](#put-it-back-for-real) the backup you made just before
the update, and start. What was saved since then is lost to the site, so
look at the new version soon after you start it. A version without a
migration you leave by the link alone.

Keep the last few versions and delete the older folders.

## When something is wrong

Everything the server and your handlers print goes to systemd's log, which
adds the time:

```
sudo journalctl -u shop -f
sudo journalctl -u shop -g '^(warning|error)'
```

The first follows it. The second shows warnings and errors only: the
server says which a line is in its first word, and not by systemd's
levels, so `-p warning` does not find them.

**When a visitor sends you a failure page**, it ends with a reference. Its
first digits are enough:

```
cd /srv/shop/current
sudo -u shop ./tigerweb/bin/tiger-web failures --data=/var/lib/shop
sudo -u shop ./tigerweb/bin/tiger-web failures --data=/var/lib/shop 3f9a0c51
sudo journalctl -u shop -g ref=3f9a0c51
```

The first lists the newest failures, the second says all that is known of
one: what your code threw, and the line. More:
[When something fails](failures.md).

**When the site does not start**, it says why and what to do, at every
try: [When it refuses to start](build-dev-deploy.md#when-it-refuses-to-start).
Your handlers have 30 seconds to be ready, migrations not counted. When
one cannot start, because a file throws as it loads, the log has the error
at once, with the file and line. After the 30 seconds the server ends, and
systemd starts it again.

**When you watch it from outside**, look for a word of your own page, not
for the code 200. A failure page is answered with 200 too.

**`tiger-web trace`** ([When a page is slow](build-dev-deploy.md#when-a-page-is-slow))
writes its file into the version's folder, which `shop` may not do here,
and says so. For the time of the trace: `sudo chown shop /srv/shop/releases/1`.

## When the disk fills up

With less than 64 MB free the server goes on showing pages and refuses to
save. It saves again by itself at 128 MB
([When it stops saving](build-dev-deploy.md#when-it-stops-saving)). A start
needs those 64 MB too. So a full disk loses nothing, but look before it is
full:

```
df -h /var/lib/shop
sudo sh -c 'du -sh /var/lib/shop/*'
```

What grows:

| | |
|---|---|
| `tiger_web.db` | Your rows |
| `tiger_web.db.wal` | A record of every save. It is never made shorter |
| `tiger_web.db.replaced-...` | The whole site as it was before a `restore`, one for each, of 130 MB and more. When you are sure that you do not need it, delete the folder whole |
| `tiger_web.db.failures` | Does not grow. It has its full size from the first start |
| `/srv/shop/releases`, `/mnt/backups` | Old versions and backups. Delete whole ones |

## What one server can do, and what it cannot

**One small server is enough for most sites.** What a second one would
give, and when: [scaling](scaling.md).

What it does not give you:

- **No second machine takes over.** When this one is down, so is the site.
  When it is lost, you go back to the last backup, and lose what was
  saved since.
- **No update without a pause.** One server runs on a database at a time,
  so the old one stops before the new one starts.
- **A power cut can take the last seconds** of what was saved. A server
  that is killed or crashes loses nothing
  ([Crashes](what-is-taken-care-of.md#crashes)).
- **128 connections at once, 64 of them live pages.** The proxy holds the
  visitors who only wait. Live pages past the 64 show the page as it was,
  and ask again until there is a place.
