#!/bin/sh
set -eu

PROXY_PORT="${PROXY_PORT:-8888}"
TS_HOSTNAME="${TS_HOSTNAME:-scottsproxy}"
TS_STATE_DIR="${TS_STATE_DIR:-/var/lib/tailscale}"
TS_SOCKET="${TS_SOCKET:-/var/run/tailscale/tailscaled.sock}"
TS_AUTHKEY="${TS_AUTHKEY:-}"
TS_EXTRA_ARGS="${TS_EXTRA_ARGS:-}"
TS_UP_ARGS="${TS_UP_ARGS:-}"

mkdir -p "$TS_STATE_DIR" /var/run/tailscale /var/log/squid /var/cache/squid /run/squid
chown -R squid:squid /var/log/squid /var/cache/squid /run/squid

# Render squid config with runtime port
sed "s/__PROXY_PORT__/${PROXY_PORT}/g" /etc/squid/squid.conf.template \
  > /etc/squid/squid.conf
chown root:root /etc/squid/squid.conf
chmod 644 /etc/squid/squid.conf

echo "==> starting tailscaled (userspace networking)"
# shellcheck disable=SC2086
tailscaled \
  --state="${TS_STATE_DIR}/tailscaled.state" \
  --socket="$TS_SOCKET" \
  --tun=userspace-networking \
  ${TS_EXTRA_ARGS} &
TS_PID=$!

# Wait for the control socket
i=0
while [ ! -S "$TS_SOCKET" ]; do
  i=$((i + 1))
  if [ "$i" -gt 50 ]; then
    echo "error: tailscaled socket never appeared" >&2
    exit 1
  fi
  sleep 0.2
done

if [ -z "$TS_AUTHKEY" ]; then
  echo "warning: TS_AUTHKEY is unset — interactive login will be required" >&2
  echo "  set -e TS_AUTHKEY=tskey-auth-... or use docker compose with .env" >&2
fi

echo "==> bringing Tailscale up (hostname=${TS_HOSTNAME})"
set -- tailscale --socket="$TS_SOCKET" up \
  --hostname="$TS_HOSTNAME" \
  --accept-dns=false \
  --ssh=false
if [ -n "$TS_AUTHKEY" ]; then
  set -- "$@" --authkey="$TS_AUTHKEY"
fi
# shellcheck disable=SC2086
if [ -n "$TS_UP_ARGS" ]; then
  set -- "$@" $TS_UP_ARGS
fi
"$@"

# Wait until we have a Tailscale IP
echo "==> waiting for Tailscale IP"
TS_IP=""
i=0
while [ -z "$TS_IP" ]; do
  TS_IP="$(tailscale --socket="$TS_SOCKET" ip -4 2>/dev/null || true)"
  i=$((i + 1))
  if [ "$i" -gt 60 ]; then
    echo "error: timed out waiting for Tailscale IP" >&2
    tailscale --socket="$TS_SOCKET" status || true
    exit 1
  fi
  sleep 0.5
done

echo "==> starting squid on 127.0.0.1:${PROXY_PORT}"
# Ship access/cache logs to docker logs (squid cannot write /dev/stdout after drop)
touch /var/log/squid/access.log /var/log/squid/cache.log
chown squid:squid /var/log/squid/access.log /var/log/squid/cache.log
tail -F /var/log/squid/access.log /var/log/squid/cache.log &
LOG_PID=$!

# -N: stay in foreground (we background the process ourselves)
squid -N -f /etc/squid/squid.conf &
PROXY_PID=$!

# Wait until the listen port accepts connections
i=0
while [ "$i" -lt 50 ]; do
  if ! kill -0 "$PROXY_PID" 2>/dev/null; then
    echo "error: squid exited during startup" >&2
    kill "$LOG_PID" 2>/dev/null || true
    exit 1
  fi
  if wget -q -O /dev/null --timeout=1 \
      --proxy=on -e "http_proxy=http://127.0.0.1:${PROXY_PORT}" \
      http://example.com/ 2>/dev/null; then
    break
  fi
  i=$((i + 1))
  sleep 0.2
done
if [ "$i" -ge 50 ]; then
  echo "warning: squid did not respond on :${PROXY_PORT} yet; continuing" >&2
fi

# Userspace mode has no kernel interface: publish squid onto the tailnet.
echo "==> exposing squid with: tailscale serve --tcp=${PROXY_PORT}"
tailscale --socket="$TS_SOCKET" serve --bg --tcp="${PROXY_PORT}" \
  "tcp://127.0.0.1:${PROXY_PORT}"

# Best-effort MagicDNS name
HOSTNAME_FQDN="$(tailscale --socket="$TS_SOCKET" status --json 2>/dev/null \
  | sed -n 's/.*"DNSName"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
  | head -n1 \
  | sed 's/\.$//')"

echo ""
echo "=============================================="
echo "  HTTP proxy ready over Tailscale (squid)"
echo "  Tailscale IP : http://${TS_IP}:${PROXY_PORT}"
if [ -n "$HOSTNAME_FQDN" ]; then
  echo "  MagicDNS     : http://${HOSTNAME_FQDN}:${PROXY_PORT}"
else
  echo "  hostname     : http://${TS_HOSTNAME}:${PROXY_PORT}"
fi
echo "  non-public destinations (RFC1918, 100.64/10, …) denied"
echo "  set http_proxy / https_proxy from a tailnet peer"
echo "=============================================="
echo ""

shutdown() {
  echo "==> shutting down"
  tailscale --socket="$TS_SOCKET" serve reset 2>/dev/null || true
  if kill -0 "$PROXY_PID" 2>/dev/null; then
    squid -k shutdown -f /etc/squid/squid.conf 2>/dev/null || kill "$PROXY_PID" 2>/dev/null || true
  fi
  kill "$LOG_PID" 2>/dev/null || true
  kill "$TS_PID" 2>/dev/null || true
  wait "$PROXY_PID" 2>/dev/null || true
  wait "$TS_PID" 2>/dev/null || true
  exit 0
}
trap shutdown INT TERM

while kill -0 "$TS_PID" 2>/dev/null && kill -0 "$PROXY_PID" 2>/dev/null; do
  sleep 2
done

echo "error: a process exited unexpectedly" >&2
squid -k shutdown -f /etc/squid/squid.conf 2>/dev/null || true
kill "$PROXY_PID" "$TS_PID" "$LOG_PID" 2>/dev/null || true
exit 1
