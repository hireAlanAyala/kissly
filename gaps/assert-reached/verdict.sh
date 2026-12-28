# Found: the right one passes, and the wrong one fails with the `assert`,
# by a request `check` made up. Missed: both pass, as today.
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 1 ] && grep -q 'assert' wrong.out; then
    echo found
fi
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 0 ]; then echo missed; fi
