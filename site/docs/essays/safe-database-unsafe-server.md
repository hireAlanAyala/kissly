# Safe database, unsafe server

Databases work incredibly hard to be deterministic.

The same thing in, the same thing out. Every time, no matter what goes wrong.

Then we put a server in front of them, and throw it all out the window.

The server makes no such promise. The same request can give a different answer, and nobody can say why.

Even the best databases have this problem. They can't fix it, because it isn't theirs. It happens before anything reaches them.

So we have the most reliable storage ever built, taking orders from the least reliable part of the system.

The server should make the same promise the database does.

It costs some speed. It's worth it.

A guarantee is only as good as the first place it's broken.
