#!/bin/bash
# gcc -wrapper hook: gcc runs every subprogram (cc1plus, as, collect2) as `<this> <prog> <args…>`.
# Route the assembler through AFL++'s afl-as (classic AFL instrumentation); everything else runs as is.
# Needed because this image's gcc is configured --with-as=/usr/bin/x86_64-linux-gnu-as, so afl-gcc's
# `-B $AFL_PATH` never reaches afl-as.
prog="$1"
shift
case "$prog" in
  */as | *-as) exec "${AFL_PATH:-/opt/toolchains/afl}/afl-as" "$@" ;;
esac
exec "$prog" "$@"
