#!/bin/sh

# Popups on Windows (modal floating panes, each on its own pseudo console):
# display-popup -E closes when its command exits, repeated popups do not leak
# console hosts, Ctrl-C reaches the popup's command, popups are resized with
# the client, a program that does not exist is only an error, pasting, exit
# statuses and display-popup -C. A client of the inner server under test runs
# in a pane of an outer server, whose capture-pane shows what the client drew.
# Must be run on Windows (Git Bash).

CMD_EXE=$(cygpath -w "$(command -v cmd.exe)")
PS_EXE=$(command -v powershell.exe)
WPS_EXE=$(cygpath -w "$PS_EXE")
PING_EXE=$(cygpath -w "$(command -v ping.exe)")

PATH=/bin:/usr/bin
TERM=screen

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)
LABEL=${TMUX_TEST_LABEL:-popup}
IN="$TEST_TMUX -L$LABEL-in"
OUTER="$TEST_TMUX -L$LABEL-out"
$IN kill-server 2>/dev/null
$OUTER kill-server 2>/dev/null
trap "$OUTER kill-server 2>/dev/null; $IN kill-server 2>/dev/null" 0 1 15
WTMUX=$(cygpath -w "$TEST_TMUX")

FAIL=0
fail() {
	echo "FAIL: $*"
	FAIL=1
}
pass() {
	echo "PASS: $*"
}

# Run PowerShell code and print its output.
ps() {
	"$PS_EXE" -NoProfile -NonInteractive -Command "$1" | tr -d '\r'
}

# Wait until a command prints the expected value; print the last value.
wait_for() {
	n=0
	while [ $n -lt ${3:-40} ]; do
		R=$(eval "$1")
		[ "$R" = "$2" ] && break
		sleep 0.5
		n=$((n + 1))
	done
	echo "$R"
}

# Lines of popup border the inner client shows.
border() {
	$OUTER capture-pane -p -t o | tr -d '\r' | grep -c '│'
}

# Console hosts the inner server has started.
conhosts() {
	ps "@(Get-CimInstance Win32_Process -Filter 'ParentProcessId=$IN_PID' |
	    Where-Object Name -eq 'conhost.exe').Count"
}

$IN -fNUL start-server \; set -g default-shell "$CMD_EXE" \; \
    new -d -s s -x 100 -y 30 </dev/null ||
	{ echo "FAIL: cannot start inner server"; exit 1; }
IN_PID=$($IN display -p '#{pid}' | tr -d '\r')
$OUTER -fNUL new -d -s o -x 120 -y 40 -- "$WTMUX" -L $LABEL-in attach -t s \
    </dev/null || { echo "FAIL: cannot start outer server"; exit 1; }
R=$(wait_for "\$IN list-clients | wc -l" 1)
[ "$R" = 1 ] || { echo "FAIL: inner client did not attach"; exit 1; }
sleep 1
BASE=$(conhosts)

# 1. display-popup -E closes when the command exits, every time, and the
# pseudo consoles go with the popups. The command waits until its output has
# been seen, however long that takes.
$IN bind -n F9 display-popup -E "echo popup-hi& \"$WTMUX\" -L$LABEL-in wait-for popup"
i=0
while [ $i -lt 8 ]; do
	$OUTER send-keys -t o F9
	R=$(wait_for "\$OUTER capture-pane -p -t o | grep -c popup-hi" 1 20)
	[ "$R" = 1 ] || break
	$IN wait-for -S popup
	R=$(wait_for border 0 20)
	[ "$R" = 0 ] || break
	i=$((i + 1))
done
[ $i = 8 ] && pass "display-popup -E closes itself" ||
	fail "display-popup -E closes itself: still open after $i"
R=$(wait_for conhosts "$BASE" 20)
[ "$R" = "$BASE" ] && pass "popups do not leak console hosts" ||
	fail "popups do not leak console hosts: $R not $BASE"

# 2. Ctrl-C reaches the command in a popup.
$IN bind -n F8 display-popup -E "\"$PING_EXE\" -n 60 127.0.0.1"
$OUTER send-keys -t o F8
sleep 2
[ "$(border)" -gt 0 ] || fail "popup with ping did not open"
$OUTER send-keys -t o C-c
R=$(wait_for border 0 20)
[ "$R" = 0 ] && pass "Ctrl-C in a popup" || fail "Ctrl-C in a popup"

# 3. A popup is resized when the client is.
$IN bind -n F7 display-popup -E -w 100 -h 12 "\"$WPS_EXE\" -NoProfile -Command \"while (1) { 'W=' + \$Host.UI.RawUI.WindowSize.Width; Start-Sleep -Milliseconds 300 }\""
$OUTER send-keys -t o F7
width() {
	$OUTER capture-pane -p -t o | tr -d '\r' | grep -o 'W=[0-9]*' | tail -1
}
R=$(wait_for width W=98 30)
[ "$R" = W=98 ] || fail "popup width: $R"
$OUTER resize-window -t o -x 60 -y 40
R=$(wait_for width W=58 30)
[ "$R" = W=58 ] && pass "popup resized with the client" ||
	fail "popup resized with the client: $R"
$OUTER send-keys -t o C-c
wait_for border 0 20 >/dev/null

# 4. A program that does not exist, which is found out when starting it: the
# command fails and the server and client go on.
R=$(timeout 30 $IN display-popup -E no-such-program-xyz a 2>&1 </dev/null)
RC=$?
case "$RC $R" in
"1 create pane failed: create process failed: no-such-program-xyz: "*)
	pass "popup with a program that does not exist" ;;
*)
	fail "popup with a program that does not exist: exit $RC, $R" ;;
esac

# 5. Pasting into a popup: only an error if the program has exited, when the
# popup is still there and Escape closes it. A program that is running gets
# the text and display-popup -C ends it.
panes() {
	$IN list-panes -t s | wc -l
}
$IN set-buffer 'set /a 6*7'
$IN bind -n F6 display-popup -x 5 -y 20 -w 40 -h 10 "echo popup-gone"
$OUTER send-keys -t o F6
wait_for "\$OUTER capture-pane -p -t o | grep -c popup-gone" 1 20 >/dev/null
wait_for "\$IN display -p -t s '#{pane_dead}' | tr -d '\r'" 1 20 >/dev/null
R=$($IN paste-buffer -t s 2>&1 | tr -d '\r')
R="$R, $(border) lines"
$OUTER send-keys -t o Escape
R="$R, $(wait_for border 0 20) lines, $(wait_for panes 1 20) panes"
[ "$R" = "target pane has exited, 8 lines, 0 lines, 1 panes" ] &&
	pass "paste into a popup that has exited" ||
	fail "paste into a popup that has exited: $R"
$IN bind -n F5 display-popup -E -T popup-title -x 5 -y 20 -w 40 -h 10 "$CMD_EXE"
$OUTER send-keys -t o F5
wait_for "\$OUTER capture-pane -p -t o | grep -c '│Microsoft'" 1 20 >/dev/null
$IN paste-buffer -t s
$OUTER send-keys -t o Enter
R=$(wait_for "\$OUTER capture-pane -p -t o | grep -c '│42'" 1 20)
[ "$R" = 1 ] && pass "paste into a popup" || fail "paste into a popup: $R"
# The path of the program, which the console host reports as its title, must
# not have replaced the title of the popup.
R=$($OUTER capture-pane -p -t o | grep -c '┌.*popup-title')
[ "$R" = 1 ] && pass "title of a popup" ||
	fail "title of a popup: $($IN display -p -t s '#{pane_title}')"
PID=$($IN display -p -t s '#{pane_pid}' | tr -d '\r')
$IN display-popup -C
running() {
	ps "@(Get-Process -Id $PID -ErrorAction SilentlyContinue).Count"
}
R="$(wait_for border 0 20) lines, $(wait_for running 0 20) running"
[ "$R" = "0 lines, 0 running" ] && pass "display-popup -C ends the program" ||
	fail "display-popup -C ends the program ($PID): $R"

# 6. display-popup and split-window -W wait and exit with the status of the
# program.
timeout 60 $IN display-popup -E "exit 3" </dev/null
R=$?
timeout 60 $IN split-window -W -t s "exit 5" </dev/null
R="$R $?"
[ "$R" = "3 5" ] && pass "exit status of a popup and a pane" ||
	fail "exit status of a popup and a pane: $R not 3 5"

R=$($IN list-clients 2>&1 | wc -l)
[ "$R" = 1 ] || fail "$R inner clients at the end"

$IN has -t s || fail "inner server is not running at the end"

if [ $FAIL -eq 0 ]; then
	echo "ALL POPUP TESTS PASSED"
	exit 0
fi
echo "SOME POPUP TESTS FAILED"
exit 1
