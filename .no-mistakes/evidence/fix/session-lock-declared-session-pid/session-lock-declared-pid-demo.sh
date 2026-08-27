#!/usr/bin/env bash
# Manual end-to-end demo of the branch's user-visible behaviour, run against a
# chosen copy of bin/fm-session-lock-lib.sh so the same real scripts can be
# exercised before and after the fix.
#
# Shape: a real three-level harness chain built from an executable named
# "claude" - launching session -> session-hosting daemon -> background session.
# The background session runs the REAL bin/fm-lock.sh at session start with the
# harness declaration (CLAUDE_PID) naming its own process, the daemon above it
# then exits, and the session finishes its turn through the REAL Stop auto-arm
# and the REAL turn-end guard. Everything printed below is what those commands
# print to an operator.
#
# usage: session-lock-declared-pid-demo.sh <repo-root> <lib-to-use> <label>
set -u
ROOT=$1 LIB_SRC=$2 LABEL=$3

HOME_DIR=$(mktemp -d "${TMPDIR:-/tmp}/fm-lock-demo.XXXXXX")
cleanup() { rm -rf "$HOME_DIR"; }
trap cleanup EXIT

mkdir -p "$HOME_DIR/state" "$HOME_DIR/bin" "$HOME_DIR/fakebin"
git init -q "$HOME_DIR"
git -C "$HOME_DIR" -c user.name=demo -c user.email=demo@example.invalid commit -q --allow-empty -m init
: > "$HOME_DIR/AGENTS.md"
: > "$HOME_DIR/state/task.meta"

for f in fm-claude-stop-autoarm.sh fm-primary-scope-lib.sh fm-supervision-lib.sh \
         fm-wake-lib.sh fm-cursor-lib.sh fm-hook-host-lib.sh fm-lock.sh fm-turnend-guard.sh; do
  cp "$ROOT/bin/$f" "$HOME_DIR/bin/$f"
done
cp "$LIB_SRC" "$HOME_DIR/bin/fm-session-lock-lib.sh"
chmod +x "$HOME_DIR/bin/fm-lock.sh" "$HOME_DIR/bin/fm-claude-stop-autoarm.sh" "$HOME_DIR/bin/fm-turnend-guard.sh"

cat > "$HOME_DIR/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
echo "$$" >> "$FM_HOME/state/arm-ran"
printf 'watcher: started pid=%s (beacon fresh)\n' "$$"
printf 'stale: demo-win actionable\n'
exit 0
SH
cat > "$HOME_DIR/bin/fm-supervision-instructions.sh" <<'SH'
#!/usr/bin/env bash
printf 'arm supervision\n'
SH
cat > "$HOME_DIR/bin/fm-watch.sh" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$HOME_DIR/bin/fm-watch-arm.sh" "$HOME_DIR/bin/fm-supervision-instructions.sh" "$HOME_DIR/bin/fm-watch.sh"

ln -s /bin/bash "$HOME_DIR/fakebin/claude"
CLAUDE_BIN="$HOME_DIR/fakebin/claude"

cat > "$HOME_DIR/launcher.sh" <<'SH'
#!/usr/bin/env bash
i=0
while [ "$i" -lt 400 ] && [ "$(ps -o ppid= -p $$ 2>/dev/null | tr -d ' ')" != 1 ]; do
  sleep 0.05; i=$((i + 1))
done
printf '%s\n' "$$" > "$FM_HOME/state/launcher-pid"
"$FM_CLAUDE_BIN" "$FM_HOME/daemon.sh" &
i=0
while [ "$i" -lt 900 ] && [ ! -e "$FM_HOME/state/finished" ]; do
  sleep 0.05; i=$((i + 1))
done
SH

cat > "$HOME_DIR/daemon.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$FM_HOME/state/daemon-pid"
"$FM_CLAUDE_BIN" "$FM_HOME/session.sh" &
i=0
while [ "$i" -lt 600 ] && [ ! -e "$FM_HOME/state/lock-done" ]; do
  sleep 0.05; i=$((i + 1))
done
exit 0
SH

cat > "$HOME_DIR/session.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$FM_HOME/state/session-pid"
# What Claude Code exports into every process it spawns for a session.
export CLAUDE_PID=$$
"$FM_HOME/bin/fm-lock.sh" > "$FM_HOME/state/session-lock.out" 2>&1
printf '%s\n' "$?" > "$FM_HOME/state/session-lock.rc"
cp "$FM_HOME/state/.lock" "$FM_HOME/state/lock-after-start" 2>/dev/null
: > "$FM_HOME/state/lock-done"
# Wait until the session-hosting daemon above has gone, as it does mid-session.
i=0
while [ "$i" -lt 600 ] && [ "$(ps -o ppid= -p $$ 2>/dev/null | tr -d ' ')" != 1 ]; do
  sleep 0.05; i=$((i + 1))
done
"$FM_HOME/bin/fm-lock.sh" status > "$FM_HOME/state/status.out" 2>&1
"$FM_HOME/bin/fm-claude-stop-autoarm.sh" </dev/null > "$FM_HOME/state/hook.out" 2>&1
printf '%s\n' "$?" > "$FM_HOME/state/hook.rc"
printf '%s' '{"session_id":"demo","stop_hook_active":false}' \
  | "$FM_HOME/bin/fm-turnend-guard.sh" --claude > "$FM_HOME/state/guard.out" 2>&1
printf '%s\n' "$?" > "$FM_HOME/state/guard.rc"
: > "$FM_HOME/state/finished"
SH
chmod +x "$HOME_DIR/launcher.sh" "$HOME_DIR/daemon.sh" "$HOME_DIR/session.sh"

env FM_HOME="$HOME_DIR" FM_CLAUDE_BIN="$CLAUDE_BIN" \
  bash -c '"$0" "$1" &' "$CLAUDE_BIN" "$HOME_DIR/launcher.sh"
i=0
while [ "$i" -lt 900 ] && [ ! -e "$HOME_DIR/state/finished" ]; do
  sleep 0.05; i=$((i + 1))
done
[ -e "$HOME_DIR/state/finished" ] || { echo "demo tree never finished"; exit 1; }

r() { tr -d '[:space:]' < "$HOME_DIR/state/$1" 2>/dev/null; }
launcher=$(r launcher-pid); daemon=$(r daemon-pid); session=$(r session-pid); recorded=$(r lock-after-start)

echo "=============================================================="
echo "  $LABEL"
echo "  session-lock lib: $LIB_SRC"
echo "=============================================================="
echo
echo "-- the real process chain the background session ran inside ---"
printf '   launching session (claude) pid %s\n     -> session-hosting daemon (claude) pid %s\n       -> background session (claude) pid %s   [declared CLAUDE_PID=%s]\n' \
  "$launcher" "$daemon" "$session" "$session"
echo
echo '-- $ fm-lock.sh                (background session start) ----'
sed 's/^/   /' "$HOME_DIR/state/session-lock.out"
echo "   exit=$(r session-lock.rc)"
echo
echo "-- state/.lock recorded at session start ---------------------"
if [ "$recorded" = "$session" ]; then
  echo "   $recorded  <- this background session's own pid (correct)"
elif [ "$recorded" = "$launcher" ]; then
  echo "   $recorded  <- the LAUNCHING session's pid (wrong identity)"
else
  echo "   $recorded  <- neither this session ($session) nor its launcher ($launcher)"
fi
echo
echo '-- $ fm-lock.sh status         (after the daemon above exited) '
sed 's/^/   /' "$HOME_DIR/state/status.out"
echo
echo '-- $ fm-claude-stop-autoarm.sh (turn end, Stop hook) ---------'
sed 's/^/   /' "$HOME_DIR/state/hook.out"
echo "   exit=$(r hook.rc)   (2 = this session claimed its home and rewoke supervision)"
[ -e "$HOME_DIR/state/arm-ran" ] \
  && echo "   supervision armed: yes" || echo "   supervision armed: NO - this session is unsupervised"
echo
echo '-- $ fm-turnend-guard.sh --claude   (turn end, blind-turn guard)'
if [ -s "$HOME_DIR/state/guard.out" ]; then sed 's/^/   /' "$HOME_DIR/state/guard.out"; else echo "   (no banner: the guard stood down)"; fi
echo "   exit=$(r guard.rc)   (0 = turn may end, 2 = turn blocked as blind)"
echo
