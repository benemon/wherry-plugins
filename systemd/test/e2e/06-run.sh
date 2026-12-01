#!/usr/bin/env bash
# Submits one run to the checkout's plugin, which 04-install.sh or 05-upgrade.sh started, through test/e2e/receiver.yaml's
# plugin profile run, whose agent is wherry dev mock as a dynamic user, and checks that it completes with the agent's
# echo of its prompt. The run fails 200/CHDIR where the plugin's unit cannot enter its work directory, as with systemd
# 258 or later and ID-mapped state directories before the plugin used the unit's StateDirectory.
. "$(dirname "$0")/common.sh"
prompt='e2e: systemd run'
for _ in $(seq 60); do
	out=$(host submit --format json --agent mock --selector e2e=run --output echo.txt --prompt "$prompt" 2>"$work/submit.err") && break
	[[ $(submit_error "$work/submit.err") == *"has no custodian yet"* ]] || break
	sleep 2
done
run=$(jq -r '.run // empty' <<<"$out" 2>/dev/null || true)
[ -n "$run" ] || fail "submit printed no run ID: $out$(cat "$work/submit.err")"
code=0
host result "$run" --timeout 5m --outputs-dir "$work/outputs/$run" >"$work/$run.reply" || code=$?
host logs "$run" >"$work/$run.log" || true
[ "$code" = 0 ] || fail "run $run: result exited $code; want 0, completed: $(cat "$work/$run.reply")"
grep -F "$prompt" "$work/outputs/$run/echo.txt" >/dev/null || fail "run $run returned no echo.txt of its prompt"
# The agent reads its working directory as getcwd(2) gives it: systemd's private directory behind the symlink.
grep -x -E "cwd /var/lib/(private/)?wherry-agents/agent-[0-9a-f]+-$run" "$work/$run.reply" >/dev/null ||
	fail "run $run did not work in its StateDirectory: $(cat "$work/$run.reply")"
echo "PASS"
