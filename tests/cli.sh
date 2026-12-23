#!/bin/zsh
# Checks the command line against a small folder with known sizes. Run ./build.sh first.
cd "$(dirname "$0")/.."
ROOT=$PWD T=$(mktemp -d) FAILED=0
trap 'chmod 755 "$T/locked"; rm -rf "$T"' EXIT
ln -s "$ROOT/build/MacDirStat.app/Contents/MacOS/MacDirStat" "$T/macdirstat"
M=$T/macdirstat D=$T/data
mkdir -p $D/big/deep $D/small "$T/locked"
mkfile 5m $D/big/deep/movie.mp4; mkfile 2m $D/big/disk.DMG; mkfile 1m "$D/small/ünï 日本.txt"
ln $D/big/disk.DMG $D/small/hardlink.dmg; ln -s / $D/small/loop; touch $D/small/$'esc\e[31m.txt'
ln -s $D $T/link; chmod 000 "$T/locked"

check() { if [[ "$2" == "$3" ]]; then echo "ok    $1"; else echo "FAIL  $1: expected [$3], got [$2]"; FAILED=1; fi }
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
code() { "$@" >/dev/null 2>&1; echo $?; }

check "version matches Info.plist" "$($M --version)" "$(plutil -extract CFBundleShortVersionString raw Info.plist)"
check "total matches du" "$($M $D --json | json 'd["bytes"]')" "$(( $(du -sk $D | cut -f1) * 1024 ))"
check "default command is tree" "$($M $D)" "$($M tree $D)"
check "follows a symlinked folder" "$($M $T/link --json)" "$($M $D --json)"
check "depth" "$($M $D -d 2 --json | json 'd["children"][0]["children"][0]["name"]')" "deep"
check "top" "$($M $D --top=1 --json | json 'len(d["children"])')" "1"
check "largest file" "$($M files $D -n 1 --json | json 'd["largest"][0]["path"].split("/")[-1]')" "movie.mp4"
check "ext ignores case and dots" "$($M files $D -e .dmg -m 1K --json | json 'len(d["largest"])')" "1"
check "min" "$($M files $D --min 3M --json | json 'len(d["largest"])')" "1"
check "types" "$($M types $D --json | json '[(t["type"],t["files"]) for t in d["types"]][:2]')" "[('mp4', 1), ('dmg', 2)]"
check "escape codes stripped" "$($M files $D -n 0 | grep -c $'\e')" "0"
check "no colour when piped" "$($M $D | grep -c $'\e')" "0"
$M map $D -o $T/m.png -s 300x200 >/dev/null
check "map size" "$(sips -g pixelWidth -g pixelHeight $T/m.png | awk '/pixel/{printf "%s ",$2}')" "300 200 "
check "missing folder" "$(code $M $T/nope)" "1"
check "file, not folder" "$(code $M $T/m.png)" "1"
check "unreadable folder" "$(code $M $T/locked)" "1"
check "unwritable map" "$(code $M map $D -o /nope/x.png)" "1"
check "unknown option" "$(code $M --bogus)" "2"
check "bad size" "$(code $M $D --min lots)" "2"
check "missing value" "$(code $M $D --top)" "2"
check "bare command shows help" "$($M | head -1)" "$($M --help | head -1)"
exit $FAILED
