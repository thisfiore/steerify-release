#!/bin/zsh
# Times the fast setup (choice setup-20s) on a folder, the way Steerify starts it: the digest in the brief,
# low effort, set_project allowed, a throwaway board. Usage: scripts/setup-time.sh <folder> [runs]
set -e
root=${0:A:h:h}; dir=${1:A}; runs=${2:-1}
bin=$root/.build/debug/SteerApp
[ -x $bin ] || (cd $root && swift build >/dev/null)
for n in $(seq 1 $runs); do
  board=$(mktemp -d)/board; mkdir -p $board; echo '{}' > $board/board.json
  cfg=$board/mcp.json
  printf '{"mcpServers":{"steerify":{"command":"%s","args":["--mcp"]}}}' $bin > $cfg
  id=${${dir:t}:l}
  brief="Steerify: this session belongs to the board item setup:$id (\"Setup: ${dir:t}\") of the project ${dir:t}. The board folder is \$STEERIFY_BOARD. Work on this item directly with the steerify skill; never ask which item to work on.

$($bin --setup-digest $dir $board)"
  t0=$(perl -MTime::HiRes=time -e 'printf "%.2f", time')
  (cd $dir && STEERIFY_BOARD=$board STEERIFY_PROJECT=$id STEERIFY_ITEM=setup:$id claude -p --effort low \
     --allowedTools mcp__steerify__set_project --mcp-config $cfg --append-system-prompt "$brief" "/steerify init setup:$id" > $board/out.txt 2>&1)
  t1=$(perl -MTime::HiRes=time -e 'printf "%.2f", time')
  secs=$(echo "$t1 - $t0" | bc)
  goal=$(node -e "const b=require('$board/board.json');console.log((b.goal||'—')+' | areas: '+Object.values(b.areas||{}).map(a=>a.name).join(', '))")
  echo "run $n · ${dir:t} · ${secs}s · $goal"
  echo "   claude said: $(tail -c 200 $board/out.txt | tr '\n' ' ')"
done
