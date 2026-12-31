# Client state sucks

Client state is a cache, but nobody calls it that.

If the browser holds something the server already knows, and the client updates it, that's a cache.

And keeping a cache correct is the hardest problem in computer science.

We took it on for every screen, and called it building UI.

Want to be a good UI developer? Stop keeping the server's data.

The server is the source of truth. Ask it, and show what it says.

The client gets what only the client knows: what's being typed, what's open, what's being dragged. Hold it for as short as you can, then let it go.

What the server knows belongs in the page, where it can be seen, and nowhere else.

It costs a trip to the server. That's the price of being right.

In server-side rendering we trust.

Signed, a React developer of 10 years. FML.

Source: [Immediate-Mode Graphical User Interfaces](https://caseymuratori.com/blog_0001), Casey Muratori, 2005.
