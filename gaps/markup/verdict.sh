# Found: the right one passes, and the wrong one fails or is refused.
# Missed: both pass, as today.
if [ "$right_exit" = 0 ] && [ "$wrong_exit" != 0 ]; then echo found; fi
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 0 ]; then echo missed; fi
