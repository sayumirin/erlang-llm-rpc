#!/bin/sh
# Run the experiments: scripts/bench.sh [quick|full] (default: full).
set -eu
SIZE=${1:-full}
rebar3 compile
erl -sname "llm_rpc_bench_$$" -noshell -pa _build/default/lib/llm_rpc/ebin \
    -eval "llm_rpc_bench:main($SIZE), halt()."
