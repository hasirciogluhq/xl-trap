#!/usr/bin/env bash
# Runs everything at -O0 and -O2, the two in parallel:
#   inline tests     the @test functions of src/ (what `xl test` runs)
#   crash CASE       test/e2e/crash.xl really crashes; its report and the way the process ends are checked
#   example          examples/demo.xl
#   kernel CPU       Linux: test/e2e/kernel booted in QEMU (built only when QEMU is missing)
#   check TARGET     Linux: the other systems, type-checked
#   test/run.sh [xlc] [stdlib dir]        (defaults: $XLC, else `xlc` on PATH; $XLANG_STD)
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
# Git Bash on Windows: xlc is a Windows program and needs `D:/a/...`, not `/d/a/...`.
command -v cygpath >/dev/null 2>&1 && root=$(cygpath -m "$root")
xlc=${1:-${XLC:-xlc}}
std=${2:-${XLANG_STD:?the stdlib directory: test/run.sh <xlc> <std> or XLANG_STD}}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
package=github.com/hasirciogluhq/xl-trap
export NO_COLOR=1

exe=; linux=
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) exe=.exe ;;
  Linux) linux=1 ;;
esac

build() {  # source output flags...
  local src=$1 out=$2; shift 2
  "$xlc" "$src" -M "std=$std" --import std -DfeatureDefaultAllocator=true -M "$package=$root/src" "$@" -o "$out"
}

# Runs a command, keeps its output, and prints `ok` or `FAIL` with it.
check() {  # name command...
  local name=$1 out; shift
  if out=$("$@" 2>&1); then echo "ok   [$name]"; else echo "FAIL [$name]"; echo "$out" | tail -60; fi
}

inline() { build "$root/src/index.xl" "./inline$exe" --test "$@" && timeout 120 "./inline$exe"; }

example() {
  build "$root/examples/demo.xl" "./demo$exe" "$@" && "./demo$exe" >demo.out || return 1
  tr -d '\r' <demo.out | diff "$root/examples/demo.out" -
}

crash() {  # case, exit status on Unix, texts the report must have (`!text`: must not)...
  local case=$1 want=$2 got out text; shift 2
  out=$(timeout 60 "./crash$exe" "$case" 2>&1)
  got=$?
  echo "$out"
  echo "exit status $got, wanted $want"
  # A shell on Windows sees only the low byte of 0xc0000005.
  if [ -n "$exe" ]; then
    [ "$got" != 124 ] || return 1
    if [ "$want" = 0 ]; then [ "$got" = 0 ] || return 1; else [ "$got" != 0 ] || return 1; fi
  else
    [ "$got" = "$want" ] || return 1
  fi
  for text; do
    echo "wanted: $text"
    case $text in
      !*) case $out in *"${text#!}"*) return 1 ;; esac ;;
      *) case $out in *"$text"*) ;; *) return 1 ;; esac ;;
    esac
  done
}

kernel() {  # cpu flags...
  local cpu=$1 out; shift
  local flags=(--target "$cpu-unknown-none" --backtrace=on)
  [ "$cpu" = aarch64 ] && flags+=(--link-arg -Wl,--image-base=0x40080000)
  "$xlc" "$root/test/e2e/kernel/$cpu.xl" -M "$package=$root/src" "${flags[@]}" "$@" -o "kernel-$cpu" || return 1
  command -v "qemu-system-$cpu" >/dev/null || { echo "no qemu-system-$cpu: built, not booted"; return 0; }
  if [ "$cpu" = x86_64 ]; then
    out=$(timeout 60 qemu-system-x86_64 -kernel "kernel-$cpu" -display none -serial stdio -no-reboot \
      -device isa-debug-exit,iobase=0xf4,iosize=4 </dev/null)
  else
    out=$(timeout 60 qemu-system-aarch64 -M virt -cpu cortex-a76 -kernel "kernel-$cpu" -display none -serial stdio </dev/null)
  fi
  echo "$out"
  case $out in *"fatal: stack overflow: write to 0x"*"checks::forever"*"all passed"*) ;; *) return 1 ;; esac
}

level() {  # -O0 or -O2, in its own directory
  local o=$1 divide=136
  cd "$work/$o" || return
  check "inline tests $o" inline "$o"
  check "example $o" example "$o"
  if ! build "$root/test/e2e/crash.xl" "crash$exe" "$o"; then echo "FAIL [crash $o]"; return; fi
  check "crash write $o" crash write 139 "fatal: access violation: write to 0x10" "store (" "crash.xl:7" "middle (" "main ("
  check "crash read $o" crash read 139 "fatal: access violation: read of 0x1000" "main ("
  check "crash jump $o" crash jump 139 "fatal: access violation: jump to 0x1230" "main ("
  # Only x86-64 has a trap for it; on arm64 the check of the compiler makes it a panic.
  case "$(uname -m)" in aarch64 | arm64) divide=134 ;; esac
  check "crash divide $o" crash divide $divide "division by zero" "main ("
  check "crash illegal $o" crash illegal 132 "fatal: illegal instruction" "illegal ("
  check "crash overflow $o" crash overflow 139 "fatal: stack overflow" "forever (" "times more"
  check "crash thread $o" crash thread 139 "fatal: stack overflow" "forever ("
  check "crash many $o" crash many 139 "fatal: access violation: write to 0x40" "faultThread ("
  check "crash panic $o" crash panic 134 "fatal: panic: no more tea" "main ("
  check "crash index $o" crash index 134 "fatal: panic: array index out of bounds" "main ("
  check "crash resume $o" crash resume 0 "resumed 7" "!fatal"
  check "crash quiet $o" crash quiet 139 "before" "!fatal"
  check "crash broken $o" crash broken 139 "fatal: access violation: write to 0x10"
  check "crash panicking $o" crash panicking 139 "fatal: access violation: write to 0x10"
  [ -n "$linux" ] || return
  check "kernel x86_64 $o" kernel x86_64 "$o"
  check "kernel aarch64 $o" kernel aarch64 "$o"
}

targets() {
  local t
  for t in aarch64-unknown-linux-gnu x86_64-pc-windows-msvc aarch64-pc-windows-msvc x86_64-apple-darwin aarch64-apple-darwin; do
    check "check $t" "$xlc" "$root/test/e2e/crash.xl" --check --target $t -M "std=$std" --import std -DfeatureDefaultAllocator=true -M "$package=$root/src"
  done
}

mkdir "$work/-O0" "$work/-O2"
level -O0 >"$work/0.log" 2>&1 &
level -O2 >"$work/2.log" 2>&1 &
[ -n "$linux" ] && targets >"$work/t.log" 2>&1
wait
cat "$work"/*.log
if grep -q '^FAIL' "$work"/*.log; then exit 1; fi
grep -q '^ok' "$work/0.log" && grep -q '^ok' "$work/2.log"
