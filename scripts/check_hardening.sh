#!/bin/zsh
# Release hardening check for a Mac archive (docs/MacAppStoreRelease.md#hardening).
# Usage: scripts/check_hardening.sh <path to .xcarchive>
# Exit 0 when no readable colour names are left; 1 when one is found.
A=$1/Products/Applications/UnderBlue.app
B=$A/Contents/MacOS/UnderBlue
M=$A/Contents/Resources/default.metallib
[[ -f $B && -f $M ]] || { echo "not a Mac UnderBlue archive: $1"; exit 2; }
fail=0
echo "defined symbols (nm -U): $(nm -U $B 2>/dev/null | wc -l | tr -d ' ')"
size -m $B | grep -E "reflstr"
# Swift field names and Metal kernel/argument names that once were readable (27 Oct, 10 Dec 2026).
for w in waterRedness redCeiling violetGuard physicalWeight lightGradient \
         UnderBlueRestoration UnderBlueFinishColor betaDirect betaBackscatter recoverability backscatterInfinity; do
  nb=$(strings -a $B | grep -c $w); nm_=$(strings -a $M | grep -c $w)
  printf "%-22s binary=%s metallib=%s\n" $w $nb $nm_
  (( nb + nm_ > 0 )) && fail=1
done
k=$(strings -a $M | grep -o 'UnderBlue[A-Za-z]*' | sort -u | wc -l | tr -d ' ')
echo "UnderBlue* names in metallib: $k"
(( k > 0 )) && fail=1
(( fail )) && echo "FAIL" || echo "PASS"
exit $fail
