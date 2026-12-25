#!/usr/bin/env bash
# Invoked by test.sh inside a private network namespace.
set -euo pipefail
awk -F: 'NR > 2 && $1 !~ /^ *lo$/ {exit 1}' /proc/net/dev
work=$1
shift
cd "$work/workspace"
export TMPDIR="$work"
"$work/nativelink" "$work/serve.json5" > "$work/server.log" 2>&1 &
worker=$!
trap 'kill "$worker" 2>/dev/null || true' EXIT
for _ in {1..100}; do
    if ! kill -0 "$worker"; then cat "$work/server.log"; exit 1; fi
    if (echo > /dev/tcp/127.0.0.1/50051) 2>/dev/null; then break; fi
    sleep 0.1
done
printf 'downloaded-payload\n' > "$work/rbe_payload.bin"
"$@" --host_jvm_args="-Djava.io.tmpdir=$work" test --repo_contents_cache="$work/repo_cache" --repository_cache="$work/no_payload_cache" --experimental_runfiles_union \
    --extra_execution_platforms=//:exec_root_rbe \
    --define=producer=remote --define="dl_url=file://$work/rbe_payload.bin" \
    --strategy=TestRunner=remote --strategy=MakeTree=remote --strategy=MakeEmptyTree=remote --strategy=ConsumeDownload=remote \
    --remote_executor=grpc://127.0.0.1:50051 --remote_default_exec_properties=cpu_count=1 \
    --remote_download_minimal --noremote_local_fallback --noremote_accept_cached \
    --nocache_test_results --test_output=errors --execution_log_json_file="$work/log.json" \
    //:merged //:download_consumed
jq -se '
  map(select(.runner == "remote" and .exitCode == 0 and .cacheHit == false)) |
  (map(select(.mnemonic == "MakeTree")) | length) == 2 and
  (map(select(.mnemonic == "MakeEmptyTree")) | length) == 3 and
  (map(select(.mnemonic == "ConsumeDownload")) | length) == 1 and
  (map(select(.mnemonic == "TestRunner")) | length) == 1
' "$work/log.json"
