# Decision: `start` is told its address, and has no default

2026-12-28, the owner. The code: `src/start_address.zig`.

## What was wrong

The server listened on every address of the machine and had no option for
another. A site behind a proxy was reached past it too, without https,
unless its owner thought of the firewall. Docker's published ports go
around `ufw` ([Docker's words](https://docs.docker.com/engine/network/packet-filtering-firewalls/#docker-and-ufw)),
so a firewall was not always an answer.

## What was decided

- **`start` without `--address=<ip>` is refused**, as it is without
  `--data` and `SECRET_KEY`, before anything is opened. The refusal gives
  the usual answers and says which we recommend: 127.0.0.1, with the proxy
  on the same machine.
- **`--development` is 127.0.0.1** when none is given, and the start's line
  says so. Its pages show what the code threw: they are for this machine.
- **All that is missing is said in one go** (`needs_check` in `main.zig`):
  nobody corrects one and meets the next.
- **`dev` takes the same `--address`**, and is 127.0.0.1 without one. It
  says at each start who reaches it, and what to type for a phone or a
  container.
- **An IP address, IPv4 or IPv6, never a name.** A name can lead to several
  addresses, and to another one tomorrow. `::` takes IPv4 callers too,
  whatever the machine's setting (`IPV6_V6ONLY` off).
- **The start's line says the address, the port and who reaches it.** The
  command that `create` and `restore` print has the address written out.
- **A port is one server's on the whole machine**, also when two would
  listen on different addresses: the shared memory, the sidecar's socket
  and the admin socket are named by the port, and the second server would
  take the first one's (`IO.port_free_check`). Two started in the same
  instant can both pass the check.

## What was refused

**A default address.** 127.0.0.1 was considered: it is safe, and right with
a proxy on the same machine. The owner: "We personally prefer no hidden
defaults and well documented recommendations". So the recommendation is in
the refusal, in the printed command and in the guide
([Which address](../guide/on-the-internet.md#which-address)), and the
person who starts the server writes it down.
