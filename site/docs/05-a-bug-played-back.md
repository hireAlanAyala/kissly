# Replay

A shop shows 2 mugs left. Someone orders 3. The order goes through, and stock now reads -1.

You try it yourself and can't make it happen, because your test shop always has plenty of mugs.

In Kissly, a check that stock can never go below zero stops that order before anything is saved, and Kissly keeps the failure with everything it saw.

<!--CODE replay_handle-->

Play it back and you see why: 2 left, 3 wanted. The code only asked "is there any stock?" instead of "is there enough?". It fails the same way every time.

Change that one question:

<!--CODE replay_fix-->

Play it back, and the order is turned away with "only 2 left". The recording stays as a test, so the bug can't quietly come back.
