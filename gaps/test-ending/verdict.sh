# Found: the test as it is written passes on the right one, and fails on
# the wrong one at the line about the hold. Missed: the right one fails
# for the worker that still runs, as today.
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 1 ] &&
    grep -q 'held_fifteen_minutes.test:12' wrong.out; then
    echo found
fi
if [ "$right_exit" = 1 ] && grep -q 'still runs at the end of the test' right.out; then
    echo missed
fi
