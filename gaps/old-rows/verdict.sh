# Found: the right one passes, and the wrong one fails in the test that
# begins from January's rows, at the terms the migration gave them.
# Missed: both pass, as when no test could begin from rows of before.
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 1 ] &&
    grep -q "keeps January's terms" wrong.out && grep -q 'ok_all_back' wrong.out &&
    grep -q 'reached from kept rows by old_terms.test' right.audit; then
    echo found
fi
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 0 ]; then echo missed; fi
