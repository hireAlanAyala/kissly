# My responsibilities as dictator

One person has the last word on Kissly. This is what that person owes it. Written for the
owner, in their voice, begun 2027-01-01. Only the owner adds to it.

## 1. I own the seams

A seam is the line where one part's responsibility ends and the next one's begins. I design
them, I see that they are built, and I hold them.

**The best architecture makes problems impossible.** It isn't there to handle them. When the
line is in the right place, the problem has nowhere to happen, and the code that handled it
can go.

**Design.** For every problem I ask first: where would the line have to be for this not to
exist? Every promise has one owner. If two parts hold it, neither does.

**Implement.** A seam is real when the code refuses to cross it. Until then it's a wish.

**Uphold.** Every shortcut across a line is reasonable on its own day. I say no to it, or I
move the line for everyone. I never leave a hole in it.

**Lean is how I know.** A good seam takes code away. If it needs more checks, more rules or
more explaining, the line is in the wrong place.

What I ask of any change:

- Which problem does it make impossible?
- Who owns that promise now, and is it only them?
- What can we delete?

Where it's done today: which checks belong to the server, the build or a language
([to-do](../plans/todo.md), "The seam between Kissly and a language").
