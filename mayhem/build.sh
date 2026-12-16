#!/usr/bin/env bash
# Builds rocksplicator's fuzz targets and its test oracle, in place under $SRC/build/mayhem (gitignored).
#
#   fuzz/   AFL-instrumented (afl-as via gcc -wrapper) + $SANITIZER_FLAGS: libcommon (common/*.cpp),
#           jsoncpp, tgrep and the two file-input harnesses. Mayhem targets.
#   test/   upstream's NORMAL flags, no sanitizers: libcommon + upstream gtest suites
#           (common/tests/{parse_config,dbconfig,segment_utils}_test.cpp) + tgrep. Run by test.sh.
#
# Re-runnable and offline: every dependency is already in the image (/usr/local, the JVM dir,
# /opt/toolchains/deps/jsoncpp-0e24e3c, /opt/toolchains/afl); objects are rebuilt on each run.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=gcc}" ; : "${CXX:=g++}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${AFL_PATH:=/opt/toolchains/afl}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX MAYHEM_JOBS AFL_PATH

cd "$SRC"
B="$SRC/build/mayhem"
JSONCPP=/opt/toolchains/deps/jsoncpp-0e24e3c/src
JVM=/usr/lib/jvm/java-8-openjdk-amd64

# Sources include "common/jsoncpp/include/json/json.h". When the common/jsoncpp submodule is not
# checked out, resolve that path to the pinned copy of the same jsoncpp commit.
mkdir -p "$B/inc/common"
ln -sfn "$JSONCPP" "$B/inc/common/jsoncpp"
# fbthrift code generation, the same command lines as upstream's rocksdb_admin/CMakeLists.txt and
# rocksdb_replicator/thrift/CMakeLists.txt (thrift_compiler is in the image, runs offline). Output goes
# to $B/gen/<dir>/gen-cpp2, so "rocksdb_admin/gen-cpp2/..." resolves like upstream's <src>/build.
G="$B/gen"
rm -rf "$G" && mkdir -p "$G/rocksdb_admin" "$G/rocksdb_replicator/thrift"
(cd "$G/rocksdb_admin" && python -mthrift_compiler.main --gen cpp2 -I. -o ./ "$SRC/rocksdb_admin/rocksdb_admin.thrift")
(cd "$G/rocksdb_replicator/thrift" && python -mthrift_compiler.main --gen cpp2:process_in_event_base -o ./ \
  "$SRC/rocksdb_replicator/thrift/replicator.thrift")
ADMIN_GEN=("$G"/rocksdb_admin/gen-cpp2/rocksdb_admin_types.cpp "$G"/rocksdb_admin/gen-cpp2/rocksdb_admin_constants.cpp)
REPL_GEN=("$G"/rocksdb_replicator/thrift/gen-cpp2/replicator_types.cpp
          "$G"/rocksdb_replicator/thrift/gen-cpp2/replicator_constants.cpp)
REPL_SRCS=(rocksdb_replicator/rocksdb_wrapper.cpp)

INC=(-I"$SRC" -I"$B/inc" -I"$G" -I"$JSONCPP/include" -I/usr/local/include -I"$JVM/include" -I"$JVM/include/linux")

COMMON_SRCS=(common/*.cpp)
JSON_SRCS=("$JSONCPP"/src/lib_json/json_reader.cpp "$JSONCPP"/src/lib_json/json_value.cpp
           "$JSONCPP"/src/lib_json/json_writer.cpp)
TGREP_SRCS=(tgrep/*.cpp)

LIB_DIRS=(-L/usr/local/lib -L"$JVM/jre/lib/amd64/server" -Wl,-rpath,/usr/local/lib -Wl,-rpath,"$JVM/jre/lib/amd64/server")
COMMON_LIBS=(-ljvm -lwangle -lfolly -lthriftcpp2 -lthriftprotocol -lthrift -laws-cpp-sdk-s3 -laws-cpp-sdk-core
             -lrocksdb -lboost_system -lboost_filesystem -lglog -lgflags -lssl -lcrypto -lzstd -lpthread -ldl)
THRIFT_LIBS=(-lthriftcpp2 -lthriftprotocol -lthrift -lfolly -lglog -lgflags -lboost_system -lssl -lcrypto
             -lzstd -lsnappy -llz4 -lbz2 -lz -lpthread -ldl)
TGREP_LIBS=(-lfolly -lthriftcpp2 -lthriftprotocol -lthrift -lgflags -lglog -lpcap -lzstd -lpthread -ldl)

# compile <objdir> <compiler + flags…> -- <sources…>: one object per source, $MAYHEM_JOBS at a time.
compile() {
  local objdir="$1"; shift
  local cmd=()
  while [ "$1" != "--" ]; do cmd+=("$1"); shift; done
  shift
  mkdir -p "$objdir"
  local src obj
  for src in "$@"; do
    obj="$objdir/$(echo "${src#/}" | tr '/' '_').o"
    printf '%s\0%s\0' "$src" "$obj"
  done | xargs -0 -n 2 -P "$MAYHEM_JOBS" bash -c '"$@" -c "$0" -o "$1"' "${cmd[@]}" -- 2>/dev/null \
    || true
  # xargs hides which file failed: recompile the missing ones serially so the error is visible.
  for src in "$@"; do
    obj="$objdir/$(echo "${src#/}" | tr '/' '_').o"
    [ -s "$obj" ] || "${cmd[@]}" -c "$src" -o "$obj"
  done
}

# ---- fuzz build: AFL-instrumented, sanitized, DWARF 3 --------------------------------------
F="$B/fuzz"
rm -rf "$F" && mkdir -p "$F/bin"
SANLINK=()
case "$SANITIZER_FLAGS" in *address*) SANLINK+=(-static-libasan) ;; esac
case "$SANITIZER_FLAGS" in *undefined*) SANLINK+=(-static-libubsan) ;; esac
# The sanitizer runtimes are linked statically (-static-libasan: binutils 2.24 rejects the
# --push-state the shared form needs). gcc 6 built them with DWARF 4, and asan_preinit.o becomes the
# binary's FIRST compile unit, so Mayhem's triage (DWARF <= 3 only) would see a DWARF-4 binary. Link
# debug-stripped copies of the runtime instead (-B for libasan_preinit.o, -L for the archives); the
# project, harness and AFL code keep their DWARF-3 info.
if [ "${#SANLINK[@]}" -gt 0 ]; then
  mkdir -p "$F/sanrt"
  for a in libasan.a libubsan.a libasan_preinit.o; do
    src="$("$CXX" -print-file-name="$a")"
    [ -f "$src" ] && strip --strip-debug -o "$F/sanrt/$a" "$src"
  done
  SANLINK+=(-B"$F/sanrt/" -L"$F/sanrt")
fi
# shellcheck disable=SC2206  # SANITIZER_FLAGS / DEBUG_FLAGS are flag lists
FUZZ_CXX=("$CXX" -wrapper "$SRC/mayhem/afl-gcc-wrapper.sh" -std=c++17 -O1 -fno-omit-frame-pointer
          $SANITIZER_FLAGS $DEBUG_FLAGS "${INC[@]}")

compile "$F/obj/common" "${FUZZ_CXX[@]}" -- "${COMMON_SRCS[@]}" "${JSON_SRCS[@]}"
# tgrep casts packet bytes to header structs at the Ethernet offset (14), so every IPv4 packet is a
# misaligned (benign on x86) access and UBSan's alignment check would halt on every input. Relax ONLY
# that check, ONLY for tgrep's own sources; ASan and the rest of UBSan stay halting.
compile "$F/obj/tgrep" "${FUZZ_CXX[@]}" -fno-sanitize=alignment -- "${TGREP_SRCS[@]}"
compile "$F/obj/thrift" "${FUZZ_CXX[@]}" -- "${ADMIN_GEN[@]}" "${REPL_GEN[@]}" "${REPL_SRCS[@]}"
compile "$F/obj/mayhem" "${FUZZ_CXX[@]}" -- mayhem/harnesses/parse_config.cpp mayhem/harnesses/dbconfig.cpp \
  mayhem/harnesses/admin_thrift_decode.cpp mayhem/harnesses/replicator_apply.cpp mayhem/lsan_off.cc
ar rcs "$F/libcommon.a" "$F"/obj/common/*.o

for h in parse_config dbconfig; do
  "${FUZZ_CXX[@]}" "${SANLINK[@]}" -o "$F/bin/$h" "$F/obj/mayhem/mayhem_harnesses_$h.cpp.o" \
    "$F/obj/mayhem/mayhem_lsan_off.cc.o" "$F/libcommon.a" "${LIB_DIRS[@]}" "${COMMON_LIBS[@]}"
done
TOBJ="$F/obj/thrift"
"${FUZZ_CXX[@]}" "${SANLINK[@]}" -o "$F/bin/admin_thrift_decode" "$F/obj/mayhem/mayhem_harnesses_admin_thrift_decode.cpp.o" \
  "$F/obj/mayhem/mayhem_lsan_off.cc.o" "$TOBJ"/*rocksdb_admin_types.cpp.o "$TOBJ"/*rocksdb_admin_constants.cpp.o \
  "${LIB_DIRS[@]}" "${THRIFT_LIBS[@]}"
"${FUZZ_CXX[@]}" "${SANLINK[@]}" -o "$F/bin/replicator_apply" "$F/obj/mayhem/mayhem_harnesses_replicator_apply.cpp.o" \
  "$F/obj/mayhem/mayhem_lsan_off.cc.o" "$TOBJ"/*replicator_types.cpp.o "$TOBJ"/*replicator_constants.cpp.o \
  "$TOBJ"/*rocksdb_wrapper.cpp.o "${LIB_DIRS[@]}" -lrocksdb "${THRIFT_LIBS[@]}"
"${FUZZ_CXX[@]}" "${SANLINK[@]}" -o "$F/bin/tgrep" "$F"/obj/tgrep/*.o "$F/obj/mayhem/mayhem_lsan_off.cc.o" \
  "${LIB_DIRS[@]}" "${TGREP_LIBS[@]}"

# ---- test build: upstream's normal flags (root CMakeLists.txt), no sanitizers, no AFL ----------
T="$B/test"
rm -rf "$T" && mkdir -p "$T/bin"
TEST_CXX=("$CXX" -std=c++17 -gdwarf-2 -O2 -Wall -fPIC -fno-omit-frame-pointer "${INC[@]}")
TESTS=(parse_config_test.cpp dbconfig_test.cpp segment_utils_test.cpp)
compile "$T/obj/common" "${TEST_CXX[@]}" -- "${COMMON_SRCS[@]}" "${JSON_SRCS[@]}"
compile "$T/obj/tgrep" "${TEST_CXX[@]}" -- "${TGREP_SRCS[@]}"
compile "$T/obj/tests" "${TEST_CXX[@]}" -- "${TESTS[@]/#/common/tests/}"
ar rcs "$T/libcommon.a" "$T"/obj/common/*.o
for t in "${TESTS[@]}"; do
  "${TEST_CXX[@]}" -o "$T/bin/${t%.cpp}" "$T/obj/tests/common_tests_$t.o" "$T/libcommon.a" -lgtest \
    "${LIB_DIRS[@]}" "${COMMON_LIBS[@]}"
done
"${TEST_CXX[@]}" -o "$T/bin/tgrep" "$T"/obj/tgrep/*.o "${LIB_DIRS[@]}" "${TGREP_LIBS[@]}"

ls -l "$F/bin" "$T/bin"
