#!/bin/bash
# Check which -cpu configurations advertise an extension in the virt DT
# riscv,isa. Expectations are for the state with both the ziccamoa and
# ziccamoc patches applied.
#
# Usage: check-ziccamoc.sh ziccamoa|ziccamoc [NEW [OLD]]
#   NEW, OLD: a QEMU worktree (uses DIR/build/qemu-system-riscv64) or a
#   qemu-system-riscv64 binary. NEW defaults to the current directory.
#   With OLD given, both results are shown per case, and cases whose
#   result differs between OLD and NEW are marked CHANGED.
# Exit status: 0 if every NEW result matches expectations, 1 otherwise.

EXT=$1
case "$EXT" in
    ziccamoa) col=2 ;;
    ziccamoc) col=3 ;;
    *) echo "usage: $0 ziccamoa|ziccamoc [new-tree-or-binary [old-tree-or-binary]]" >&2
       exit 2 ;;
esac
command -v dtc >/dev/null || { echo "dtc not found" >&2; exit 2; }

resolve() {
    local p=${1:-.}
    [ -d "$p" ] && p=$p/build/qemu-system-riscv64
    [ -x "$p" ] || { echo "not executable: $p" >&2; exit 2; }
    echo "$p"
}
NEW=$(resolve "$2") || exit 2
OLD=
if [ -n "$3" ]; then
    OLD=$(resolve "$3") || exit 2
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Expected: yes = advertised, no = not advertised, error = QEMU must refuse.
# cpu model / options                              ziccamoa ziccamoc
cases=(
    "max                                               yes      yes"
    "rv64                                              yes      no"
    "rv64,zacas=on                                     yes      yes"
    "rv64,zacas=off                                    yes      no"
    "rv64,a=off,zawrs=off                              no       no"
    "rv64,a=off,zawrs=off,zaamo=on                     yes      no"
    "rv64,zaamo=off                                    yes      no"
    "rva22s64                                          yes      no"
    "thead-c906                                        yes      no"
    "rv64,h=off,zacas=on,priv_spec=v1.11.0                   yes      no"
    "rv64,h=off,a=off,zawrs=off,zaamo=on,priv_spec=v1.11.0   yes      no"
    "rv64,a=off,zawrs=off,zacas=on                     error    error"
)

# run_case BINARY CPU: sets $got (yes/no/error) and $detail
run_case() {
    if ! "$1" -M virt,dumpdtb="$tmp/v.dtb" -cpu "$2" -display none \
            >"$tmp/log" 2>&1; then
        got=error
        detail=$(head -1 "$tmp/log")
        return
    fi
    local isa
    isa=$(dtc -q -I dtb -O dts "$tmp/v.dtb" | grep -m1 'riscv,isa = ')
    case "$isa" in *_"$EXT"_*|*_"$EXT"\"*) got=yes ;; *) got=no ;; esac
    detail=$(grep -m1 -i warn "$tmp/log")
}

echo "new: $NEW"
[ -n "$OLD" ] && echo "old: $OLD"
fail=0
for c in "${cases[@]}"; do
    read -r -a f <<<"$c"
    cpu=${f[0]}
    want=${f[$((col - 1))]}

    run_case "$NEW" "$cpu"
    if [ "$got" = "$want" ]; then
        result=PASS
    else
        result=FAIL
        fail=1
    fi

    if [ -n "$OLD" ]; then
        new_got=$got new_detail=$detail
        run_case "$OLD" "$cpu"
        [ "$got" != "$new_got" ] && changed=CHANGED || changed=
        printf '%-5s %-54s want=%-5s old=%-5s new=%-5s %-7s %s\n' \
            "$result" "$cpu" "$want" "$got" "$new_got" "$changed" "$new_detail"
    else
        printf '%-5s %-54s want=%-5s got=%-5s %s\n' \
            "$result" "$cpu" "$want" "$got" "$detail"
    fi
done

[ $fail -eq 0 ] && echo "all cases passed" || echo "some cases failed"
exit $fail
