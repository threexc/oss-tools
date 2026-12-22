#!/bin/bash
# Build every thp_sfence.S variant and run it on each QEMU build dir given.
# A correct QEMU passes every case.
# Usage: ./run_thp_tests.sh QEMU_BUILD_DIR [QEMU_BUILD_DIR...]
set -u
trap 'echo; exit 130' INT   # Ctrl+C stops the whole run
CC=${CC:-riscv64-linux-gnu-gcc}
SRC=$(dirname "$0")/thp_sfence.S
OUT=${OUT:-./thp-out}
CPU=${CPU:-rv64,h=true,svnapot=true}

# name  assembler flags                  (comment: what it checks)
cases=(
  "4k-fence-touched         -DLEVEL=0"                          # control: plain 4K page
  "napot-fence-base         -DLEVEL=0 -DNAPOT -DFENCE_OFF=0"    # Svnapot 64K
  "napot-fence-touched      -DLEVEL=0 -DNAPOT -DFENCE_OFF=0x1000"
  "mega-fence-base          -DLEVEL=1 -DFENCE_OFF=0"            # THP case from review
  "mega-fence-touched       -DLEVEL=1 -DFENCE_OFF=0x1000"       # control: exact page
  "mega-fence-last          -DLEVEL=1 -DFENCE_OFF=0x1ff000"     # other page in superpage
  "mega-fence-all           -DLEVEL=1 -DFENCE_ALL"              # control: full flush
  "giga-fence-base          -DLEVEL=2 -DFENCE_OFF=0"
  "giga-fence-touched       -DLEVEL=2 -DFENCE_OFF=0x1000"
  "virt-4k-fence-touched    -DVIRT -DLEVEL=0"                   # control: VS-mode 4K
  "virt-napot-fence-base    -DVIRT -DLEVEL=0 -DNAPOT"
  "virt-mega-fence-base     -DVIRT -DLEVEL=1 -DFENCE_OFF=0"     # guest THP in VS-mode
  "virt-mega-fence-touched  -DVIRT -DLEVEL=1 -DFENCE_OFF=0x1000"
)

[ $# -ge 1 ] || { echo "usage: $0 QEMU_BUILD_DIR..." >&2; exit 1; }
mkdir -p "$OUT"

printf '%-25s' case; for b in "$@"; do printf ' %-10s' "$(basename "$(dirname "${b%/}")")"; done; echo
for c in "${cases[@]}"; do
  read -r name flags <<<"$c"
  $CC -nostdlib -static -mcmodel=medany -Wl,-Ttext=0x80000000 -Wl,--no-relax \
      $flags -o "$OUT/$name.elf" "$SRC" || exit 1
  printf '%-25s' "$name"
  for b in "$@"; do
    timeout --foreground 10 "$b/qemu-system-riscv64" -M virt -m 3G -cpu "$CPU" -bios none \
        -nodefaults -display none \
        -kernel "$OUT/$name.elf"
    rc=$?
    case $rc in
      0) r=PASS ;; 1) r=STALE ;; 2) r=TRAP ;; 124) r=HANG ;; *) r="rc=$rc" ;;
    esac
    printf ' %-10s' "$r"
  done
  echo
done
