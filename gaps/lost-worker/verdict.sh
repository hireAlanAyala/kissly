# Found: the right one passes and the wrong one fails. Missed: both pass,
# as today, when no test can lose a worker without its failure action.
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 1 ]; then echo found; fi
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 0 ]; then echo missed; fi
