#!/usr/bin/env bash
# Checks the receiver examples and READMEs of the plugins named as arguments, or of every plugin without arguments.
# Each README holds exactly one install region, which the wherry documentation site includes. Inside it, outside fenced
# code opened by ``` or ~~~, every link is absolute (http, https or mailto) and no heading is above ##. Then each
# drain_timeout stays at least 10 seconds below its platform's stop window, since a stop takes up to drain_timeout plus
# 5 seconds, the Kubernetes receiver limits the volume ownership pass and its fsGroup patch sets fsGroup, and the Nomad
# jobs render the bundle and the local configuration from their Nomad variable, and the systemd README's dynamic-user
# install record reads no path under /wherry. Then fails on a shell script in
# examples/, and on any tracked file outside a changelog that names a command or variable wherry removed; the pattern is
# assembled from fragments so this file is scanned like every other.
set -euo pipefail
cd "$(dirname "$0")/.."
status=0

failed() {
	echo "FAIL: $*"
	status=1
}

# value prints the first match of the sed group in the regular expression $2 in the file $1.
value() { sed -n "s/$2/\\1/p" "$1" | head -n 1; }

# window checks that the drain_timeout $2, in whole seconds such as 20s, is at least 10 seconds below the stop window
# $3, in whole seconds such as 30 or 30s, for the example $1.
window() {
	local drain=${2%s} stop=${3%s}
	if ! [[ $drain =~ ^[0-9]+$ && $stop =~ ^[0-9]+$ ]]; then
		failed "$1: drain_timeout '$2' and stop window '$3' must be whole seconds"
	elif ((drain + 10 > stop)); then
		failed "$1: drain_timeout ${drain}s is not at least 10 seconds below the stop window, ${stop}s"
	else
		echo "$1: drain_timeout ${drain}s, stop window ${stop}s"
	fi
}

# templates prints each template block of the Nomad job $1, its comment lines excluded, as its destination, a tab, and
# its data's lines joined by spaces without their indentation.
templates() {
	awk '
		heredoc { if ($1 == "EOT") heredoc = 0; else { sub(/^[ \t]+/, ""); data = data (data == "" ? "" : " ") $0 }; next }
		/^[ \t]*#/ { next }
		!depth && /^[ \t]*template[ \t]*\{[ \t]*$/ { depth = 1; dest = ""; data = ""; next }
		!depth { next }
		/^[ \t]*data[ \t]*=[ \t]*<<-?EOT[ \t]*$/ { heredoc = 1; next }
		/^[ \t]*destination[ \t]*=/ { dest = $0; sub(/^[^"]*"/, "", dest); sub(/".*$/, "", dest); next }
		/\{[ \t]*$/ { depth++; next }
		/^[ \t]*\}[ \t]*$/ && --depth == 0 { print dest "\t" data }
	' "$1"
}

plugins=("$@")
[ $# -gt 0 ] || plugins=(nomad kubernetes systemd)
# Each procedure is included as a page section by the wherry documentation site.
# Check both boundaries so a missing closing marker cannot silently include the reference.
for plugin in "${plugins[@]}"; do
	file="$plugin/README.md"
	if ! awk '
		function fail(message) { printf "FAIL: %s:%d: %s\n", FILENAME, FNR, message; bad = 1 }
		$0 == "<!-- #region install -->" {
			starts++; if (inside || ends) fail("misplaced install region start")
			inside = 1; next
		}
		$0 == "<!-- #endregion install -->" {
			ends++; if (!inside) fail("install region end without start")
			inside = 0; next
		}
		inside {
			# A fence opens with three or more backticks or tildes and closes with the same character.
			if (match($0, /^[[:space:]]*(```|~~~)/)) {
				char = substr($0, RSTART + RLENGTH - 1, 1)
				if (fence == "") fence = char
				else if (fence == char) fence = ""
				next
			}
			if (fence != "") next
			rest = $0
			while (match(rest, /\]\(/)) {
				rest = substr(rest, RSTART + RLENGTH)
				if (rest !~ /^(https?:\/\/|mailto:)/) fail("relative link inside install region")
			}
			if ($0 ~ /^ {0,3}#[[:space:]]/) fail("install region heading must start at ##")
		}
		END {
			if (starts != 1 || ends != 1 || inside)
				fail("expected exactly one complete install region")
			exit bad
		}
	' "$file"; then
		status=1
	fi
done

drain='^drain_timeout: *\([^ #]*\).*$'
for plugin in "${plugins[@]}"; do
	case $plugin in
	kubernetes)
		window examples/kubernetes "$(value examples/kubernetes/config.yaml "$drain")" \
			"$(value examples/kubernetes/receiver.yaml '^ *terminationGracePeriodSeconds: *\([^ #]*\).*$')"
		grep -x '        fsGroupChangePolicy: OnRootMismatch' examples/kubernetes/receiver.yaml >/dev/null ||
			failed "examples/kubernetes/receiver.yaml: an ownership pass on every mount opens signing.key to its group"
		grep -v '^ *#' examples/kubernetes/fsgroup.yaml | grep -E '[{ ,]fsGroup: *[0-9]+' >/dev/null ||
			failed "examples/kubernetes/fsgroup.yaml: sets no fsGroup"
		grep -E -x ' *(# )?- path: fsgroup.yaml' examples/kubernetes/kustomization.yaml >/dev/null ||
			failed "examples/kubernetes/kustomization.yaml: does not reference fsgroup.yaml"
		if command -v kubectl >/dev/null; then
			kustomize=$(mktemp -d)
			cp examples/kubernetes/* "$kustomize"
			touch "$kustomize/receiver.bundle"
			sed 's|^  # - path: fsgroup.yaml$|  - path: fsgroup.yaml|' examples/kubernetes/kustomization.yaml >"$kustomize/kustomization.yaml"
			if rendered=$(kubectl kustomize "$kustomize"); then
				grep -E -x ' +fsGroup: [0-9]+' <<<"$rendered" >/dev/null &&
					grep -E -x ' +fsGroupChangePolicy: OnRootMismatch' <<<"$rendered" >/dev/null ||
					failed "examples/kubernetes: the receiver rendered with fsgroup.yaml lacks fsGroup or OnRootMismatch"
			else
				failed "examples/kubernetes: kubectl kustomize cannot render the receiver with fsgroup.yaml"
			fi
			rm -rf "$kustomize"
		fi
		;;
	nomad)
		window examples/nomad/wherry-receiver.nomad.hcl "$(value examples/nomad/config.yaml "$drain")" \
			"$(value examples/nomad/wherry-receiver.nomad.hcl '^ *kill_timeout *= *"\([^"]*\)".*$')"
		window examples/nomad/wherry-receiver-host.nomad.hcl "$(value examples/nomad/config-host.yaml "$drain")" \
			"$(value examples/nomad/wherry-receiver-host.nomad.hcl '^ *kill_timeout *= *"\([^"]*\)".*$')"
		for job in examples/nomad/wherry-receiver.nomad.hcl examples/nomad/wherry-receiver-host.nomad.hcl; do
			rendered=$(templates "$job")
			variable='"nomad/jobs/wherry-receiver"'
			[ "$job" != examples/nomad/wherry-receiver.nomad.hcl ] ||
				variable='(printf "nomad/jobs/%s" (env "NOMAD_JOB_ID"))'
			for item in bundle:secrets/receiver.bundle config:local/config.yaml; do
				grep -F -x "${item#*:}	{{ with nomadVar $variable }}{{ .${item%%:*} }}{{ end }}" \
					<<<"$rendered" >/dev/null ||
					failed "$job: ${item#*:} is not rendered from the item ${item%%:*} of its Nomad job variable alone"
			done
		done
		for config in examples/nomad/config.yaml examples/nomad/config-host.yaml; do
			[ "$(value "$config" '^bundle: *\(.*\)$')" = /secrets/receiver.bundle ] ||
				failed "$config: bundle is not the rendered /secrets/receiver.bundle"
		done
		;;
	systemd)
		window examples/systemd "$(value examples/systemd/config.yaml "$drain")" \
			"$(value examples/systemd/wherry-receiver.service '^TimeoutStopSec=\([^ #]*\).*$')"
		if ! awk '
			$0 == "<!-- #region install -->" { install = 1; next }
			$0 == "<!-- #endregion install -->" { install = 0; next }
			install && /^[[:space:]]*```yaml[[:space:]]*$/ { yaml = 1; blocks++; next }
			yaml && /^[[:space:]]*```/ { yaml = 0; next }
			yaml && /^[[:space:]]*user:/ { user = 1 }
			yaml && /\/wherry\// { wherry = 1 }
			END { exit blocks != 1 || (wherry && !user) }
		' systemd/README.md; then
			failed "systemd/README.md: the dynamic-user install record uses a path under /wherry"
		fi
		;;
	*) failed "no example for $plugin" ;;
	esac
done

if scripts=$(git ls-files 'examples/*.sh') && [ -n "$scripts" ]; then
	echo "$scripts"
	failed "a shell script is in the deployment path; use the platform's own tool"
fi

removed="wherry ""admin|WHERRY_""TRUST|wherry ""init\\b|--ca""-file|prompt""_file|--super-user-password""-file|wherry ""wait\\b|operator (tenant|pool|receiver) ""|(receiver|pool) (apply|show|remove|suspend|resume|rotate-key)\\b""|tenant (add|remove|host|pool)\\b""|--rotate""-key|add --host\\b.*--for""ce|operator apply --(pool|receiver)\\b.*--fi""le\\b"
if hits=$(git grep -n -P "$removed" -- . ':!*CHANGELOG*'); then
	echo "$hits"
	failed "tracked files name a command or variable wherry removed"
fi
exit "$status"
