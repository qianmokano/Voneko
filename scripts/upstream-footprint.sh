#!/usr/bin/env bash
# Reports how far Voneko departs from upstream, or resolves the routine
# conflicts of an upstream merge. See docs/upstream-baseline.md.
#
#   scripts/upstream-footprint.sh [upstream-ref]   footprint (default upstream/master)
#   scripts/upstream-footprint.sh --resolve        during a merge: keep "drop" paths
#                                                  deleted, list everything else
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
list=docs/upstream-removed.list

# Prints "drop", "port" or nothing for a path.
classify() {
	local path=$1 kind glob
	while read -r kind glob _; do
		case $kind in drop | port) ;; *) continue ;; esac
		# shellcheck disable=SC2053 # glob match on purpose
		if [[ $path == $glob ]]; then
			echo "$kind"
			return
		fi
	done <"$list"
}

if [[ ${1:-} == --resolve ]]; then
	git rev-parse -q --verify MERGE_HEAD >/dev/null || { echo "no merge in progress" >&2; exit 1; }
	remaining=0
	while IFS= read -r line; do
		status=${line:0:2} path=${line:3}
		kind=$(classify "$path")
		if [[ ($status == DU || $status == UD) && $kind == drop ]]; then
			git rm -q -- "$path"
			echo "kept deleted: $path"
		else
			echo "resolve by hand ($status${kind:+, $kind}): $path"
			remaining=$((remaining + 1))
		fi
	done < <(git status --porcelain | grep -E '^(DD|AU|UD|UA|DU|AA|UU) ')
	echo "$remaining conflict(s) left"
	exit 0
fi

ref=${1:-upstream/master}
base=$(git merge-base HEAD "$ref")
echo "upstream base: $(git log -1 --format='%h %cs' "$base") (merge-base with $ref)"
echo "compared with: the working tree (tracked files)"
echo
diff() { git diff -M "$@" "$base"; }

# Upstream files the fork edits, excluding Voneko's own files.
modified=$(diff --diff-filter=M --name-only)
count=$(grep -c . <<<"$modified" || true)
read -r added removed < <(diff --diff-filter=M --numstat | awk '{a+=$1; d+=$2} END {print a+0, d+0}')
echo "upstream files modified: $count (+$added -$removed lines)"
diff --diff-filter=M --numstat | sort -k1,1nr -k2,2nr | awk '{printf "  %5s %5s  %s\n", "+"$1, "-"$2, $3}' | head -15
[[ $count -gt 15 ]] && echo "  ..."
echo

# Upstream files the fork deletes, checked against the list.
drop=0 port=0 unlisted=()
while IFS= read -r path; do
	[[ -z $path ]] && continue
	case $(classify "$path") in
	drop) drop=$((drop + 1)) ;;
	port) port=$((port + 1)) ;;
	*) unlisted+=("$path") ;;
	esac
done < <(diff --diff-filter=D --name-only)
echo "upstream files deleted: $((drop + port + ${#unlisted[@]})) (drop $drop, port $port, unlisted ${#unlisted[@]})"
for path in ${unlisted[@]+"${unlisted[@]}"}; do echo "  unlisted: $path"; done
echo

echo "upstream files renamed: $(diff --diff-filter=R --name-only | grep -c . || true)"
diff --diff-filter=R --name-status | awk '{print "  " $2 " -> " $3}' | head -5
echo "files only in Voneko: $(diff --diff-filter=A --name-only | grep -c . || true)"
[[ ${#unlisted[@]} -eq 0 ]]
