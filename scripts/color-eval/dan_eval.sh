#!/bin/zsh
# Usage: dan_eval.sh <outName> [sourcesDir]
# Report-only set from docs/DANBenchmark.md: renders the DAN article sources and scores them against the article edits.
set -e
source ${0:A:h}/common.sh
O=$HT_EVAL_OUT/$1
export HT_EVAL_SOURCES=${2:-$HT_EVAL_SOURCES}
build_eval $O
DATA=$HT_EVAL_DATA/eval/dan
mkdir -p $O/sheet
( cd $O && HT_EVAL_PNG=1 HT_EVAL_LOG=1 ./eval $DATA/raw $DATA/ref dan.csv all sheet > dan.log 2>&1 )
python3 - $O/dan.csv <<'PY'
import csv, sys
rows = {(r["image"], r["variant"]): r for r in csv.DictReader(open(sys.argv[1]))}
variants = ["original", "grayworld", "combined", "uniform"]
print("dE76 to the article edit\nid    " + "".join(f"{v:>11}" for v in variants))
for n in ("d4.jpg", "d3.jpg", "d1.jpg"):
    print(f"{n[:2]:<6}" + "".join(f"{float(rows[n, v]['deltaE']):11.2f}" for v in variants))
PY
echo $O
