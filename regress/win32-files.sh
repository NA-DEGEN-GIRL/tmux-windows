#!/bin/sh

# Windows client file I/O. A client that is not attached (run from a shell or
# a tool) reads and writes files, pipes and its standard input and output for
# the server: load-buffer, save-buffer, show-buffer, source-file and their "-"
# forms. None may hang and output must not have LF turned into CRLF. Also the
# paths these take: relative, wildcards, ~ and the other ways to write a drive.
# Must be run on Windows (Git Bash or similar).

PATH=/bin:/usr/bin
TERM=screen

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)
TMUX="$TEST_TMUX -L${TMUX_TEST_LABEL:-files}"
TMUX2="$TEST_TMUX -L${TMUX_TEST_LABEL:-files}-2"
$TMUX kill-server 2>/dev/null
$TMUX2 kill-server 2>/dev/null

DIR=$(mktemp -d)
trap "$TMUX kill-server 2>/dev/null; $TMUX2 kill-server 2>/dev/null; rm -rf $DIR" \
    0 1 15
WDIR=$(cygpath -w "$DIR")

FAIL=0
fail() {
	echo "FAIL: $1"
	FAIL=1
}
pass() {
	echo "PASS: $1"
}

# Run a tmux command with a time limit so that a hang is a failure.
t() {
	timeout 20 $TMUX "$@"
}

# Compare a file with the expected bytes, or fail showing what was there.
check() {
	if printf "$2" | cmp -s - "$3"; then
		pass "$1"
	else
		fail "$1: got $(od -c "$3" | head -3 | tr '\n' ' ')"
	fi
}

t -fNUL new -d -s files -x 80 -y 24 </dev/null || {
	echo "FAIL: new-session"
	exit 1
}

# 1. load-buffer from a file, show-buffer to stdout.
printf 'hello\nworld' >$DIR/in.txt
t load-buffer -b in "$WDIR\\in.txt" </dev/null || fail "load-buffer FILE"
t show-buffer -b in >$DIR/out.txt </dev/null
check "load-buffer FILE, show-buffer" 'hello\nworld' $DIR/out.txt

# 2. load-buffer from a pipe on stdin.
printf 'a\nb' | t load-buffer -b stdin - || fail "load-buffer - exited $?"
t show-buffer -b stdin >$DIR/out.txt </dev/null
check "load-buffer - from a pipe" 'a\nb' $DIR/out.txt

# 3. A larger pipe, in many reads, arrives intact.
i=0
: >$DIR/big.txt
while [ $i -lt 4000 ]; do
	echo "line $i of the big input with some padding text" >>$DIR/big.txt
	i=$((i + 1))
done
t load-buffer -b big - <$DIR/big.txt || fail "load-buffer - (big)"
t save-buffer -b big - >$DIR/out.txt </dev/null
if cmp -s $DIR/big.txt $DIR/out.txt; then
	pass "load-buffer -, save-buffer - ($(wc -c <$DIR/big.txt) bytes)"
else
	fail "big buffer differs: $(wc -c <$DIR/out.txt) bytes"
fi

# 4. save-buffer to a file truncates, -a appends.
t set-buffer -b s 'first line
second line' </dev/null
t save-buffer -b s "$WDIR\\save.txt" </dev/null || fail "save-buffer FILE"
check "save-buffer FILE" 'first line\nsecond line' $DIR/save.txt
t set-buffer -b s 'xy' </dev/null
t save-buffer -b s "$WDIR\\save.txt" </dev/null
check "save-buffer FILE truncates" 'xy' $DIR/save.txt
t save-buffer -a -b s "$WDIR\\save.txt" </dev/null
check "save-buffer -a FILE appends" 'xyxy' $DIR/save.txt

# 5. Output to stdout has LF line endings.
t display -p -t files 'x#{session_name}' >$DIR/out.txt </dev/null
check "display -p" 'xfiles\n' $DIR/out.txt
t list-sessions -F '#{session_name}' >$DIR/out.txt </dev/null
check "list-sessions" 'files\n' $DIR/out.txt
t send-keys -t files 'echo capture-marker' Enter </dev/null
n=0
while [ $n -lt 100 ]; do
	t capture-pane -p -t files >$DIR/out.txt </dev/null
	grep -q '^capture-marker' $DIR/out.txt && break
	sleep 0.1
	n=$((n + 1))
done
if ! grep -q '^capture-marker' $DIR/out.txt; then
	fail "capture-pane -p: marker not found"
elif od -c $DIR/out.txt | grep -q '\\r'; then
	fail "capture-pane -p has CR"
else
	pass "capture-pane -p"
fi

# 6. source-file from a file, from stdin, and -n (parse only).
printf 'set -g @files_src yes\n' >$DIR/src.conf
t source-file "$WDIR\\src.conf" </dev/null || fail "source-file FILE"
t show -gv @files_src >$DIR/out.txt </dev/null
check "source-file FILE" 'yes\n' $DIR/out.txt
printf 'set -g @files_stdin ok\n' | t source-file - || fail "source-file -"
t show -gv @files_stdin >$DIR/out.txt </dev/null
check "source-file -" 'ok\n' $DIR/out.txt
printf 'set -g @files_n set\n' >$DIR/n.conf
t source -n "$WDIR\\n.conf" </dev/null || fail "source -n exited $?"
t show -gqv @files_n >$DIR/out.txt 2>&1 </dev/null
if grep -q set $DIR/out.txt; then
	fail "source -n ran the file"
else
	pass "source -n parses only"
fi
printf 'set -g @files_bad {\n' >$DIR/bad.conf
t source -n "$WDIR\\bad.conf" >$DIR/out.txt 2>&1 </dev/null
r=$?
if [ $r -eq 0 ] || [ $r -eq 124 ] || ! grep -q 'bad.conf' $DIR/out.txt; then
	fail "source -n of a bad file: exit $r, $(cat $DIR/out.txt)"
else
	pass "source -n reports errors"
fi

# 7. Paths and contents that are not ASCII.
mkdir -p "$DIR/한글 폴더"
printf '안녕하세요\n세계' >"$DIR/한글 폴더/입력.txt"
t load-buffer -b ko "$WDIR\\한글 폴더\\입력.txt" </dev/null ||
    fail "load-buffer non-ASCII path"
t save-buffer -b ko "$WDIR\\한글 폴더\\출력.txt" </dev/null ||
    fail "save-buffer non-ASCII path"
if cmp -s "$DIR/한글 폴더/입력.txt" "$DIR/한글 폴더/출력.txt"; then
	pass "non-ASCII path and contents"
else
	fail "non-ASCII path and contents"
fi

# 8. A missing file is an error, not a hang.
t load-buffer -b none "$WDIR\\missing.txt" >$DIR/out.txt 2>&1 </dev/null
r=$?
if [ $r -eq 0 ] || [ $r -eq 124 ]; then
	fail "load-buffer of a missing file: exit $r"
else
	pass "load-buffer of a missing file fails"
fi

# Check what the last source-file set @src to.
sourced() {
	t show -gqv @src >$DIR/out.txt </dev/null
	check "$1" "$2\n" $DIR/out.txt
	t set -g @src unset </dev/null
}

# 9. source-file with a relative path, whatever is in the directory's name.
for d in 'my-proj.d' 'a b_c' '[x]' '한글 폴더'; do
	mkdir -p "$DIR/$d/sub"
	echo "set -g @src '$d'" >"$DIR/$d/one.conf"
	(cd "$DIR/$d" && t source-file one.conf </dev/null)
	sourced "source-file one.conf in '$d'" "$d"
	(cd "$DIR/$d/sub" && t source-file '..\one.conf' </dev/null)
	sourced "source-file ..\\one.conf in '$d'" "$d"
done

# 10. source-file with wildcards: the files are in order, those starting with
# a dot are left out, and a name with brackets in it can still be given.
mkdir -p "$DIR/[c].d/x" "$DIR/[c].d/y"
for f in 20-b 10-a 30-c .hidden x/1 y/2; do
	echo "set -ga @src ' $f'" >"$DIR/[c].d/$f.conf"
done
echo not a command >"$DIR/[c].d/other.txt"
cd "$DIR/[c].d"
t source-file '*.conf' </dev/null
sourced "source-file *.conf" 'unset 10-a 20-b 30-c'
t source-file '[!1]0-?.CONF' '?\*.conf' </dev/null
sourced "source-file with ?, [!1] and a directory" 'unset 20-b 30-c x/1 y/2'
cd "$DIR"
t source-file "$WDIR\\[c].d\\x\\*.conf" '[c].d/y/2.conf' </dev/null
sourced "source-file in a directory with brackets" 'unset x/1 y/2'

# 11. A file that does not exist is an error, but not with -q.
for f in missing.conf 'missing*.conf' "$WDIR\\no\\such.conf"; do
	t source-file "$f" >$DIR/out.txt 2>&1 </dev/null
	r=$?
	t source-file -q "$f" >$DIR/quiet.txt 2>&1 </dev/null
	q=$?
	if [ $r -ne 1 ] || ! grep -q 'No such file' $DIR/out.txt; then
		fail "source-file $f: exit $r, $(cat $DIR/out.txt)"
	elif [ $q -ne 0 ] || [ -s $DIR/quiet.txt ]; then
		fail "source-file -q $f: exit $q, $(cat $DIR/quiet.txt)"
	else
		pass "source-file and source-file -q of $f"
	fi
done
echo 'set -g @src last' >$DIR/last.conf
t source-file -q missing.conf last.conf </dev/null
sourced "source-file -q goes on to the next file" last
cd /

# 12. Other forms of path: \\?\C:\, and /c/ as MSYS and Cygwin programs write
# it (Git Bash changes that itself unless it is told not to).
UDIR=/$(cygpath -m "$DIR" | tr -d :)
for d in "\\\\?\\$WDIR\\" "$UDIR/" "/cygdrive$UDIR/"; do
	(
		export MSYS_NO_PATHCONV=1
		t source-file "${d}last.conf" </dev/null
		t load-buffer -b form "${d}in.txt" </dev/null
		t save-buffer -b form "${d}form.txt" </dev/null
	)
	sourced "source-file ${d}last.conf" last
	check "load-buffer and save-buffer ${d}..." 'hello\nworld' $DIR/form.txt
	rm -f $DIR/form.txt
done

# The same for -f, which is for a new server to read.
for f in "$UDIR/last.conf" "/cygdrive$UDIR/last.conf"; do
	(
		export MSYS_NO_PATHCONV=1
		timeout 60 $TMUX2 -f "$f" new -d -s conf </dev/null
		timeout 20 $TMUX2 show -gqv @src </dev/null >$DIR/out.txt
		timeout 20 $TMUX2 kill-server </dev/null
	)
	check "-f $f" 'last\n' $DIR/out.txt
done
(
	export MSYS_NO_PATHCONV=1
	t source-file /dev/null </dev/null &&
	    t save-buffer -b in /dev/null </dev/null &&
	    t load-buffer /dev/null </dev/null
) && pass "files can be /dev/null" || fail "files can be /dev/null"

# 13. The home directory, using a second server which has the test directory
# as its own. The configuration file is found in .config and read only once
# even if XDG_CONFIG_HOME is the same directory, and prompt history is loaded
# and saved. cmd.exe and PowerShell do not expand ~, so tmux must.
home() {
	(
		HOME=$WDIR
		USERPROFILE=$WDIR
		XDG_CONFIG_HOME=$(cygpath -m "$DIR")/.config
		export HOME USERPROFILE XDG_CONFIG_HOME
		timeout 60 $TMUX2 "$@" </dev/null
	)
}
mkdir -p $DIR/.config/tmux
cat >$DIR/.config/tmux/tmux.conf <<EOF
set -ga @src x
set -g history-file ~/history
EOF
echo 'command:display one' >$DIR/history
home new -d -s home -x 80 -y 24 || fail "new-session with ~/.config"
home show -gqv @src >$DIR/out.txt
check "~/.config/tmux/tmux.conf is read once" 'x\n' $DIR/out.txt
home show-prompt-history -T command >$DIR/out.txt
if grep -q 'display one' $DIR/out.txt; then
	pass "prompt history is loaded"
else
	fail "prompt history: $(cat $DIR/out.txt)"
fi
home source-file '~/last.conf' '~\la*.conf' || fail "source-file ~"
home show -gqv @src >$DIR/out.txt
check "source-file ~/last.conf" 'last\n' $DIR/out.txt
home load-buffer -b tilde '~\in.txt' || fail "load-buffer ~"
home show-buffer -b tilde >$DIR/out.txt
check 'load-buffer ~\in.txt' 'hello\nworld' $DIR/out.txt
rm -f $DIR/history
home kill-server
n=0
until [ -s $DIR/history ] || [ $n -ge 50 ]; do
	sleep 0.2
	n=$((n + 1))
done
tr -d '\r' <$DIR/history >$DIR/out.txt
check "prompt history is saved" 'command:display one\n' $DIR/out.txt

$TMUX kill-server 2>/dev/null
[ $FAIL -eq 0 ] && echo "ALL FILE TESTS PASSED"
exit $FAIL
