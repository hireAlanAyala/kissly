# Does it work?

Writing code is getting cheap, so knowing whether it works is becoming the expensive part.

Say you run a music studio, and you ask an agent for a waiting list. When someone cancels, the first band in line gets the room. Ten minutes later it's done, with thirty tests, all passing.

On Friday at eight, two bands turn up for the same room.

One customer had pressed Cancel twice. The first press gave the room to the first band in line. The second press gave it to the next.

## We used to understand code by writing it

When you typed every line yourself, you met the odd cases on the way. You got to Cancel and stopped, because you had to write what happens when somebody presses it again.

It was slow, and the slow part was where you learned what your software does. Now it arrives finished, and you meet it as a stranger.

## Nobody reads as fast as an agent writes

You can read one change with care. By the tenth that day you're skimming. By Friday you approve whatever is green.

## A test that shares the mistake will pass

The agent did write tests. Thirty of them.

But they came from the same understanding as the code. It never thought of a second press, so it never tested one. Thirty green ticks said the code does what the agent meant.

## Proof has to be as cheap as code

Code that takes minutes to write can't take a week to trust.

So write the rule as something a machine can run: one room, one band. Then let the machine try to break it. Press twice. Cancel from two phones at once. Stop the server halfway. It can play thousands of evenings like that Friday before the first real one.

## A machine can check a rule. Only you can choose it.

Does the room go to the band that waited longest, or to the one that plays every week? How long do they have to answer before it goes to the next?

No agent knows, and no test can tell you. That used to be what you got to once the code was done. Now it's the job.
