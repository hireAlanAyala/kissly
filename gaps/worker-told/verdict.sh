# Found: the right one passes, and the wrong one fails at the line that
# says what the worker was given.
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 1 ] &&
    grep -q 'it was given {"amount": 1200}' wrong.out; then
    echo found
fi
