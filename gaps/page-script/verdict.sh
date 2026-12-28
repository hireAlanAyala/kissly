# Found: the right one passes and the wrong one fails. Missed: both pass,
# as today, when nothing presses the page's button.
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 1 ]; then echo found; fi
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 0 ]; then echo missed; fi
