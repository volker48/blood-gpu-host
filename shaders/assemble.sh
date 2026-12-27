#!/bin/bash
set -euo pipefail

fail() {
	echo "assemble.sh: $*" >&2
	exit 1
}

case ${1:-} in
metal | wgsl) language=$1 ;;
*) fail "usage: assemble.sh metal|wgsl [output]" ;;
esac
[[ $# -le 2 ]] || fail "unexpected argument: $3"

# Both languages have the same stages and declaration order. Validate the
# pair even when building just one host.
root=$(dirname "${BASH_SOURCE[0]}")
files=()
listed=" "
while IFS= read -r stage || [[ -n $stage ]]; do
	[[ $stage =~ ^[a-z][a-z0-9_]*$ ]] || fail "invalid stage in order.txt: '$stage'"
	[[ $listed != *" $stage "* ]] || fail "duplicate stage in order.txt: $stage"
	listed+="$stage "
	for file in "$root/stages/$stage".{metal,wgsl}; do
		[[ -f $file && -s $file ]] || fail "missing or empty fragment: $file"
	done
	files+=("$root/stages/$stage.$language")
done <"$root/order.txt"
[[ ${#files[@]} -gt 0 ]] || fail "empty order.txt"

find "$root/stages" \( -name '*.metal' -o -name '*.wgsl' \) -print0 |
	while IFS= read -r -d '' file; do
		name=${file#"$root/stages/"}
		[[ ${name%.*} =~ ^[a-z][a-z0-9_]*$ && $listed == *" ${name%.*} "* ]] || fail "fragment absent from order.txt: $file"
	done

assemble() {
	cat "${files[@]}"
}

if [[ $# -eq 1 ]]; then
	assemble
else
	assemble >"$2"
	assemble | cmp - "$2" || fail "stale or incomplete shader: $2"
fi
