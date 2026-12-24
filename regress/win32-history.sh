#!/bin/sh

# Lines printed in a pane are neither lost nor repeated when it is resized.
#
# A pseudo console has no history and draws its whole screen again after it
# changes size. If a line is not in the same place in tmux it is written over,
# so splitting and closing panes used to remove a part of the history each
# time.

PATH=/bin:/usr/bin
TERM=screen

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)
LABEL=${TMUX_TEST_LABEL:-history}
TMUX="$TEST_TMUX -L$LABEL"
$TMUX kill-server 2>/dev/null

OUT=$(mktemp -d)
trap "$TMUX kill-server 2>/dev/null; rm -rf $OUT" 0 1 15
BASH_W=$(cygpath -w /usr/bin/bash.exe)

FAIL=0
fail() {
	echo "FAIL: $*"
	FAIL=1
}
pass() {
	echo "PASS: $*"
}

# lines.sh KIND COUNT: print numbered lines and, except for "exit", wait.
cat >$OUT/lines.sh <<EOF
WIDE=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
i=1
while [ \$i -le \$2 ]; do
	case \$1 in
	wide) printf 'L%03d %s\n' \$i \$WIDE;;
	*) printf 'L%03d\n' \$i;;
	esac
	i=\$((i + 1))
done
case \$1 in
above)
	printf '\033[6A';;
alternate)
	printf '\033[?1049halternate'
	until [ -e $OUT/leave ]; do sleep 0.2; done
	printf '\033[?1049l';;
exit)
	exit 0;;
esac
sleep 600
EOF

# start WINDOW KIND COUNT: run it in a 60x24 window.
start() {
	$TMUX new-window -d -n $1 -- "$BASH_W" --norc --noprofile \
	    "$(cygpath -w $OUT/lines.sh)" $2 $3 </dev/null
	$TMUX resize-window -t $1 -x 60 -y 24
}

# capture WINDOW: the numbers of the lines in the pane and its history.
capture() {
	$TMUX capture-pane -p -S - -t $1.0 | tr -d '\r' | grep -o '^L[0-9]*'
}

# ready WINDOW TEXT: wait until the pane has printed this.
ready() {
	n=0
	until $TMUX capture-pane -p -t $1.0 | grep -q "$2"; do
		n=$((n + 1))
		[ $n -ge 100 ] && fail "$1: no $2" && return
		sleep 0.2
	done
}

# check WINDOW COUNT NAME: every line must be there once.
check() {
	capture $1 >$OUT/out
	L=$(sort -u $OUT/out | wc -l)
	D=$(sort $OUT/out | uniq -d | wc -l)
	S=$($TMUX display -p -t $1.0 '#{pane_width}x#{pane_height}' | tr -d '\r')
	if [ $L -eq $2 ] && [ $D -eq 0 ]; then
		pass "$3 ($S)"
	else
		fail "$3 ($S): $L of $2 lines, $D more than once"
	fi
}

$TMUX -fNUL set -g window-size manual \; new -d -s h -x 60 -y 24 </dev/null ||
	exit 1
start taller narrow 60
start split narrow 60
start wider wide 60
start narrower wide 60
start both wide 60
start shorter above 60
start few wide 5
start alternate alternate 60
for i in taller split wider narrower both shorter; do
	ready $i L060
done
ready few L005
ready alternate alternate
sleep 1

$TMUX resize-window -t taller -x 60 -y 40
$TMUX split-window -d -t split
$TMUX resize-window -t wider -x 100 -y 24
$TMUX resize-window -t narrower -x 50 -y 24
$TMUX resize-window -t both -x 50 -y 40
$TMUX resize-window -t shorter -x 60 -y 14
$TMUX resize-window -t few -x 50 -y 24
$TMUX resize-window -t alternate -x 60 -y 40
sleep 2
$TMUX kill-pane -t split.1
touch $OUT/leave
ready alternate L060
sleep 2

check taller 60 "taller"
check split 60 "split and closed"
check wider 60 "wider with wrapped lines"
check narrower 60 "narrower with wrapped lines"
check both 60 "narrower and taller"
check shorter 60 "shorter with the cursor above the last lines"
check few 5 "narrower with space at the bottom"
check alternate 60 "taller in the alternate screen"

# The new space is at the bottom, as in the pseudo console, so what is typed
# next goes to the right place.
R=$($TMUX display -p -t taller '#{cursor_y}' | tr -d '\r')
[ "$R" = 23 ] && pass "cursor stays where it was" ||
	fail "cursor stays where it was: $R"

# A pane whose program has exited has no pseudo console to draw it, so it is
# filled from the history as usual.
$TMUX set -g remain-on-exit on
start dead exit 60
n=0
until [ "$($TMUX display -p -t dead '#{pane_dead}' | tr -d '\r')" = 1 ] ||
    [ $n -ge 100 ]; do
	sleep 0.2
	n=$((n + 1))
done
$TMUX resize-window -t dead -x 60 -y 40
sleep 1
check dead 60 "taller when dead"

$TMUX kill-server 2>/dev/null
[ $FAIL -eq 0 ] && echo "ALL HISTORY TESTS PASSED"
exit $FAIL
