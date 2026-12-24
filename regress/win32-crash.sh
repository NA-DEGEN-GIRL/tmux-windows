#!/bin/sh

# Commands that used to crash the server, and every session with it. First a
# program that does not exist, for each command that starts one: Unix finds
# out in the new process, but on Windows starting it fails and tmux must undo
# what it has done so far. Then other crashes, most of them fixed upstream.
# Must be run on Windows (Git Bash or similar).

PATH=/bin:/usr/bin
TERM=screen

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)
TMUX="$TEST_TMUX -L${TMUX_TEST_LABEL:-crash}"
CMD_EXE=$(cygpath -w "${COMSPEC:-C:/Windows/System32/cmd.exe}")
$TMUX kill-server 2>/dev/null

OUT=$(mktemp)
trap 'rm -f $OUT; $TMUX kill-server 2>/dev/null' 0 1 15

FAIL=0
fail() {
	echo "FAIL: $1"
	FAIL=1
}
pass() {
	echo "PASS: $1"
}

t() {
	timeout 60 $TMUX "$@" </dev/null
}

# Expand a format for a target.
fmt() {
	t display -p -t "$1" "$2" 2>&1 | tr -d '\r'
}

# Print one line for each window, or each pane, of a target.
windows() {
	t list-windows -t "$1" -F "$2" 2>&1 | tr -d '\r' | tr '\n' ' '
}
panes() {
	t list-panes -t "$1" -F "$2" 2>&1 | tr -d '\r' | tr '\n' ' '
}

# Start a server with a session that is there only to keep it running.
start() {
	t kill-server 2>/dev/null
	n=0
	until t ls 2>&1 | grep -q 'no server'; do
		[ $n -ge 50 ] && break
		sleep 0.2
		n=$((n + 1))
	done
	t -fNUL start-server \; set -g default-shell "$CMD_EXE" \; \
	    new -d -s keep -x 80 -y 24 || {
		echo "FAIL: cannot start server"
		exit 1
	}
	SERVER=$(fmt keep '#{pid}')
}

# Start a new session called s, without the last one.
session() {
	t kill-session -t =s 2>/dev/null
	t new -d -s s -x 80 -y 24 || fail "new-session"
}

# is NAME VALUE EXPECTED: compare after checking the server is the same one.
is() {
	R=$(fmt keep '#{pid}')
	if [ "$R" != "$SERVER" ]; then
		fail "$1: the server died ($R)"
		start
		return 1
	fi
	if [ "$2" != "$3" ]; then
		fail "$1: '$2' not '$3'"
		return 1
	fi
	pass "$1"
}

# Run a command that must fail because it is given a program that does not
# exist, and say so.
missing() {
	if t "$@" -- no-such-program-xyz a b >$OUT 2>&1; then
		fail "$*: no error"
	elif ! grep -q 'no-such-program-xyz' $OUT; then
		fail "$*: $(cat $OUT)"
	fi
}

start

# 1. A new pane: the window is left as it was, zoomed or not.
session
missing split-window -t s
is "split-window" "$(panes s '#{pane_width}x#{pane_height}')" "80x24 "
missing new-pane -t s
is "new-pane" "$(panes s '#{pane_width}x#{pane_height}')" "80x24 "
t split-window -h -t s
missing split-window -b -f -t s
missing split-window -Z -t s
is "split-window -bf, -Z" "$(panes s '#{pane_width}x#{pane_height}')" \
    "40x24 39x24 "

# 2. A new window or session.
session
missing new-window -t s
missing new-window -d -t s:5
missing new-session -d -s bad
is "new-window" "$(windows s '#{window_index}')" "0 "
t has-session -t =bad 2>/dev/null && fail "new-session: left a session"

# 3. new-window -k has already killed the old window: another becomes the
# current one, or if there is none the session is closed.
session
t new-window -d -t s:1
missing new-window -k -t s:0
is "new-window -k" "$(windows s '#{window_index}#{window_flags}')" "1* "
missing new-window -k -t s:1
t has-session -t =s 2>/dev/null && fail "new-window -k: session has no window"
is "new-window -k of the only window" "$(fmt keep '#{session_name}')" keep

# 4. respawn-pane and respawn-window leave a dead pane, which can be used
# again. The old process exits meanwhile; that must not close the pane. The
# pane keeps the command it was given last, so give it one that exists.
session
t split-window -t s
missing respawn-pane -k -t s:0.1
sleep 2
is "respawn-pane -k" \
    "$(panes s '#{pane_index}:#{pane_dead}:#{pane_dead_status}')" \
    "0:0: 1:1:127 "
t send-keys -R -t s:0.1
t capture-pane -p -P -t s:0.1 >/dev/null
is "send-keys -R, capture-pane -P" "$(fmt s:0.1 '#{pane_dead}')" 1
t respawn-pane -t s:0.1 "$CMD_EXE" || fail "respawn-pane of a dead pane"
is "respawn-pane again" "$(fmt s:0.1 '#{pane_dead}')" 0
missing respawn-window -k -t s:0
sleep 2
is "respawn-window -k" \
    "$(panes s '#{pane_index}:#{pane_dead}:#{pane_dead_status}')" "0:1:127 "
t respawn-window -t s:0 "$CMD_EXE" || fail "respawn-window of a dead pane"
is "respawn-window again" "$(panes s '#{pane_index}:#{pane_dead}')" "0:0 "

# 5. Closing a session with detach-on-destroy next or previous.
for d in next previous; do
	session
	t set -t s detach-on-destroy $d
	t kill-session -t =s
	is "detach-on-destroy $d" "$(fmt keep '#{session_name}')" keep
done

# 6. {active} and {current} from a client that has no session.
t display -p -t '{active}' x >$OUT 2>&1
t display -p -t '{current}' x >>$OUT 2>&1
is "{active} without a session" "$(grep -c 'no current client' $OUT)" 2

# 7. Resizing a pane while the window is zoomed.
session
t split-window -h -t s \; split-window -v -t s
for f in '-L 3' '-R 3' '-U 3' '-D 3' '-x 20' '-y 5'; do
	t resize-pane -Z -t s:0.1 \; resize-pane -t s:0.1 $f
	t resize-pane -Z -t s:0.2 \; resize-pane -t s:0.1 $f
done
is "resize-pane when zoomed" "$(fmt s '#{window_panes}#{window_zoomed_flag}')" 30

# 8. The largest window index.
session
t new-window -d -t s:2147483647
t new-window -d -a -t s:2147483647 2>/dev/null
t set -t s base-index 2147483647 \; move-window -r -t s 2>/dev/null
is "largest window index" "$(windows s '#{window_index}')" "0 2147483647 "

# 9. Killing from tree mode, without being asked, the pane it is in and then
# the session. This needs a client; one in control mode will do, which stays
# until its input ends when the trap removes $OUT.
session
t split-window -t s
while [ -e $OUT ]; do sleep 1; done 2>/dev/null |
    timeout 600 $TMUX -C attach -t s >/dev/null 2>&1 &
n=0
until [ -n "$(t list-clients -t s)" ]; do
	[ $n -ge 50 ] && { fail "no client"; break; }
	sleep 0.2
	n=$((n + 1))
done
t choose-tree -y -t s:0.1 \; send-keys -t s:0.1 x
n=0
until [ "$(panes s '#{pane_index}')" = "0 " ] || [ $n -ge 25 ]; do
	sleep 0.2
	n=$((n + 1))
done
is "choose-tree -y killing its pane" "$(panes s '#{pane_index}')" "0 "
t choose-tree -s -y -f '#{==:#{session_name},s}' -t s \; send-keys -t s x
n=0
while t has-session -t =s 2>/dev/null; do
	[ $n -ge 25 ] && { fail "choose-tree -y did not kill its session"; break; }
	sleep 0.2
	n=$((n + 1))
done
is "choose-tree -y killing its session" "$(fmt keep '#{session_name}')" keep

[ $FAIL -eq 0 ] && echo "ALL CRASH TESTS PASSED"
exit $FAIL
