#!/bin/bash
# Exercise the decision block with isolated state and no network or systemd.
set -eu
dir=$(mktemp -d)
trap 'rm -f "$dir"/{decision,click,pref,changes}; rmdir "$dir"' EXIT
sed -n '/^state=/,$p' "$(dirname "$0")/rdnet-panel-failover" | sed 's@/run/rdnet-click@click@' > "$dir/decision"
(
cd "$dir"
pref=pref
sleep(){ :; }
systemctl(){ :; }
apply_route(){ active=$1; echo "$1" >>changes; }
probe(){
 local target=$1
 if [[ $target == panel ]]; then
   [[ $broken == no ]] || return 1
   target=$active
 fi
 [[ $target == "$healthy" ]]
}
check(){ (current=$1; active=$1; healthy=$2; broken=$3; source ./decision); }
check wg wg no
test ! -e changes
echo hetz >pref
check wg hetz no
check hetz hetz no
check hetz reality no
test "$(cat changes)" = $'hetz\nreality'
if check reality wg yes; then exit 1; fi
test "$(tail -2 changes)" = $'wg\nreality'
echo PASS
)
