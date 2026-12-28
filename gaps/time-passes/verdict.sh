# Found: the right one passes, and the wrong one fails with the `assert`.
# Missed: both pass, as today, when no made-up request comes later than
# the second its run began.
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 1 ] && grep -q 'assert' wrong.out; then
    echo found
fi
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 0 ]; then echo missed; fi
