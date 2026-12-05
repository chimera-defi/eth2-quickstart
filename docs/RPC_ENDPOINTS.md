# Ethereum mainnet RPC endpoints

Which mainnet JSON-RPC to point a tool at, and how to run your own. Checked 2026-12-05 21:2xZ from the project's build host with `eth_blockNumber` (no key, no auth).

## Self-hosted (this project's own node)

`https://rpc.sharedtools.org/rpc` ran on the lab node (Nethermind + Prysm, set up with this repo and exposed through the [Nginx RPC setup](../README.md#nginx-rpc-setup)). That node was stopped on 2026-09-26 and is gone: `curl` to the host now fails with `Failed to connect to rpc.sharedtools.org port 443 ... Couldn't connect to server` (connection refused). Do not use it until a node is brought back on that name.

To run your own, follow the [Quickstart](../README.md#quickstart) and then the Nginx or Caddy RPC section. Keep an RPC node that serves other people behind rate limits (`EDGE_RPC_CACHE_MIN_USES`, see `exports.sh`).

## Free public endpoints that answered

| Endpoint | Result | Note |
|---|---|---|
| `https://ethereum-rpc.publicnode.com` | head `0x1956001` | answered every call |
| `https://eth.drpc.org` | head `0x1956001` | free tier, rate limited |
| `https://rpc.mevblocker.io` | head `0x1956001` | MEV-protected tx path, reads work |
| `https://1rpc.io/eth` | head `0x1956000` | one block behind at the time |

These did not work from the build host: `https://eth.llamarpc.com` (Cloudflare challenge page), `https://cloudflare-eth.com` (`-32046 Cannot fulfill request`), `https://rpc.ankr.com/eth` (needs an API key), `https://eth.merkle.io` (`-32005 Rate limit exceeded`).

Public endpoints are fine for reads and cross-checks. They drop archive and `debug_*`/`trace_*` calls and rate limit, so do not build a service on them. Check one yourself:

```bash
curl -s -X POST -H 'Content-Type: application/json' \
  --data '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' \
  https://ethereum-rpc.publicnode.com
```
