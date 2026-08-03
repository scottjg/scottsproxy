# ScottsProxy

Docker container that joins your [Tailscale](https://tailscale.com) tailnet
and runs an HTTP(S) forward proxy ([Squid](http://www.squid-cache.org/)).
Connect from any device on the tailnet and route outbound web traffic through
this host.

Uses **userspace Tailscale networking** only — no `NET_ADMIN`, no `/dev/net/tun`.
Squid listens on localhost; `tailscale serve` publishes it on the tailnet.
Destination ACLs deny tailnet CGNAT, RFC1918, and other non-public ranges.

```
your devices ──(Tailscale serve)──▶ container squid ──▶ public internet only
```

## Requirements

- Docker + Docker Compose
- A Tailscale account and [auth key](https://login.tailscale.com/admin/settings/keys)
  - Prefer **reusable**, not necessarily ephemeral
  - Optionally tag it (e.g. `tag:scottslist-proxy`) and lock down ACLs

## Quick start

Image: [`ghcr.io/scottjg/scottsproxy`](https://github.com/scottjg/scottsproxy/pkgs/container/scottsproxy)
(`latest` on `main`; also `v*` release tags after you push a tag).

```bash
cp .env.example .env
# edit .env — set TS_AUTHKEY

docker compose up -d
docker compose logs -f
```

Or plain Docker:

```bash
docker run --rm -it \
  -e TS_AUTHKEY=tskey-auth-... \
  -e TS_HOSTNAME=scottsproxy \
  -v ts-state:/var/lib/tailscale \
  ghcr.io/scottjg/scottsproxy:latest
```

To build locally instead of pulling: `docker compose up -d --build`.

Look for:

```text
Tailscale IP : http://100.x.y.z:8888
MagicDNS     : http://scottsproxy.tailnet-name.ts.net:8888
```

## Use it

On any tailnet peer:

```bash
export http_proxy=http://scottsproxy:8888
export https_proxy=http://scottsproxy:8888
# or the 100.x address / fully-qualified MagicDNS name

curl -I https://example.com
```

Browser / system settings: HTTP proxy host = MagicDNS name or `100.x` IP, port `8888`.

### One-shot curl without env

```bash
curl -x http://scottsproxy:8888 https://ifconfig.me
```

### Sanity-check destination blocking

Public internet should work; tailnet / private targets should be denied by Squid:

```bash
PROXY=http://scottsproxy.tail86053.ts.net:8888

curl -sI --max-time 10 --proxy "$PROXY" https://example.com
# expect HTTP/2 200 (or similar)

curl -sv --max-time 5 --proxy "$PROXY" http://100.64.0.1/   # or a real peer
curl -sv --max-time 5 --proxy "$PROXY" http://192.168.1.1/
# expect "Access Denied" / forbidden from Squid, not a real response
```

## Configuration

| Variable       | Default | Description                                      |
|----------------|---------|--------------------------------------------------|
| `TS_AUTHKEY`   | (required) | Tailscale auth key                            |
| `TS_HOSTNAME`  | `scottsproxy` | Node name on the tailnet                  |
| `PROXY_PORT`   | `8888`  | Port Squid + `tailscale serve` use               |
| `TS_UP_ARGS`   | empty   | Extra flags passed to `tailscale up`             |

State lives in a Docker volume (`ts-state`) so the node identity survives restarts.

Destination denylist lives in `squid.conf` (`to_nonpublic` ACLs): `10/8`,
`172.16/12`, `192.168/16`, **`100.64/10` (Tailscale)**, loopback, link-local,
ULA IPv6, etc. MagicDNS names that resolve into those ranges are blocked after DNS.

## Security notes

- Squid only listens on **127.0.0.1** inside the container. Peers reach it only
  via Tailscale Serve (not the Docker bridge / host port).
- Do **not** publish port `8888` publicly unless you intentionally want that.
- Pair with Tailscale ACLs so only clients you trust can dial TCP `8888` on the
  proxy tag.

Example ACL snippet:

```json
{
  "tagOwners": {
    "tag:scottslist-proxy": ["autogroup:admin"]
  },
  "grants": [
    {
      "src": ["autogroup:member"],
      "dst": ["tag:scottslist-proxy"],
      "ip": ["8888"]
    },
    {
      "src": ["tag:scottslist-proxy"],
      "dst": ["autogroup:internet"],
      "ip": ["*"]
    }
  ]
}
```

(Or use classic `acls` rules if you have not migrated to grants.)

## How it works

1. `tailscaled --tun=userspace-networking` joins the tailnet (no kernel TUN).
2. Squid binds `127.0.0.1:PROXY_PORT` and denies non-public destinations.
3. `tailscale serve --tcp=PROXY_PORT` forwards tailnet traffic to Squid.
4. Peers set `http(s)_proxy` to the node’s MagicDNS / Tailscale IP on that port.

## Tailscale version

Builds default to the **latest stable** release (`TS_VERSION=latest` →  
`https://pkgs.tailscale.com/stable/tailscale_latest_<arch>.tgz`).

```bash
docker compose build --no-cache   # pick up a new release
docker compose build --build-arg TS_VERSION=1.98.10   # pin
```

## Ops

```bash
docker compose logs -f
docker compose exec scottsproxy tailscale status
docker compose down             # stop (keeps volume / node state)
docker compose down -v          # stop and forget node identity
```

## License

MIT
