# What the list says of what the worker is given, without the tests' names.
said() {
    grep 'refund_card given' "$1" |
        sed -E 's/[a-z0-9_]+\.test//g; s/ and more//; s/[ ,]+/ /g; s/ $//'
}
# Found: the list tells a rule tested both ways from one tested one way.
# Missed: it says the same of both, as today.
if [ "$right_exit" = 0 ] && [ "$wrong_exit" = 0 ] && [ -n "$(said right.audit)" ]; then
    if [ "$(said right.audit)" = "$(said wrong.audit)" ]; then echo missed; else echo found; fi
fi
