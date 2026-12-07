#!/bin/sh
# Runs the export thread in LÖVE against local servers: HTTP, HTTPS through libcurl with a trusted
# and an untrusted certificate, and a lua-https request that never returns. For CI on Ubuntu: it
# trusts a test certificate system-wide with sudo. LOVE overrides the LÖVE binary.
set -eu
love=${LOVE:-love}
dir=$(mktemp -d)
for name in trusted untrusted; do
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
    -addext subjectAltName=DNS:localhost -keyout "$dir/$name.key" -out "$dir/$name.crt" 2>/dev/null
done
sudo cp "$dir/trusted.crt" /usr/local/share/ca-certificates/otel-export-test.crt
sudo update-ca-certificates >/dev/null
python3 tests/export/server.py 8080 & pids=$!
python3 tests/export/server.py 8443 "$dir/trusted.crt" "$dir/trusted.key" & pids="$pids $!"
python3 tests/export/server.py 8444 "$dir/untrusted.crt" "$dir/untrusted.key" & pids="$pids $!"
trap 'kill $pids' EXIT
sleep 1
export SDL_VIDEODRIVER=dummy

OTEL_TEST_BACKEND=curl OTEL_TEST_URLS="http://localhost:8080/v1/traces https://localhost:8443/v1/traces https://localhost:8444/v1/traces" \
  timeout -k 5 120 "$love" tests/export | tee "$dir/curl.out"
grep -Eq 'RESULT http://localhost:8080/v1/traces +200 ' "$dir/curl.out"
grep -Eq 'RESULT https://localhost:8443/v1/traces +200 ' "$dir/curl.out"
grep -Eq 'RESULT https://localhost:8444/v1/traces +[^ ]' "$dir/curl.out"
! grep -Eq 'RESULT https://localhost:8444/v1/traces +(200|nil) ' "$dir/curl.out" # the untrusted certificate must be refused

# A fake lua-https whose request never returns: each export must still end in a timeout.
echo 'return { request = function() require("socket").sleep(1e9) end }' > "$dir/https.lua"
LUA_PATH="$dir/?.lua;;" OTEL_TEST_BACKEND=lua_https OTEL_TEST_URLS="https://localhost:8443/a https://localhost:8443/b" \
  timeout -k 5 120 "$love" tests/export | tee "$dir/hang.out"
test "$(grep -Ec 'RESULT https://localhost:8443/[ab] +timeout' "$dir/hang.out")" = 2
