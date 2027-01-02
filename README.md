# Ethereum Node Quick Setup

[![CI Build and Test](https://github.com/chimera-defi/eth2-quickstart/actions/workflows/ci.yml/badge.svg)](https://github.com/chimera-defi/eth2-quickstart/actions/workflows/ci.yml)
[![Shell Script Validation](https://github.com/chimera-defi/eth2-quickstart/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/chimera-defi/eth2-quickstart/actions/workflows/shellcheck.yml)
[![Frontend CI](https://github.com/chimera-defi/eth2-quickstart/actions/workflows/frontend.yml/badge.svg)](https://github.com/chimera-defi/eth2-quickstart/actions/workflows/frontend.yml)
[![Security Validation](https://github.com/chimera-defi/eth2-quickstart/actions/workflows/security.yml/badge.svg)](https://github.com/chimera-defi/eth2-quickstart/actions/workflows/security.yml)

**🌐 Website & blog:** [eth2quickstart.com](https://eth2quickstart.com) — quick start, supported clients, and the [Ethereum client bake-off](https://eth2quickstart.com/blog/ethereum-client-bakeoff) write-up. Presenting or sharing the blog and slide deck? See the **[Blog & Presentation Guide](docs/BLOG_GUIDE.md)** — deep-link sharing, speaker notes, print-to-PDF, and the live [slide deck](https://eth2quickstart.com/deck/bakeoff.html).

Set up a full Ethereum node (execution + consensus client, MEV, hardened OS) on a fresh Linux
server with simple shell scripts containing community best practices. Checkpoint sync is
preconfigured, so you save at least 2 days compared to the CoinCashew and Someresat guides — and
you end up with your own uncensored, unmetered RPC node. Supports 7 execution × 6 consensus
clients for servers, home solo stakers, and pool node operators.

**Start here:** [Quickstart](#quickstart) — one command on a fresh host.

**⚠️ Security Notice:** Don't blindly run scripts near sensitive data. Review scripts before execution.

## Table of Contents

- [Quickstart](#quickstart) — [one-liner bootstrap](#one-liner-bootstrap-recommended-for-fresh-hosts), [command wrapper](#unified-command-wrapper-human--agent-friendly), [step-by-step install](#installation), [service unit names](#service-unit-names-canonical)
- [For External Agents](#for-external-agents) — skill, MCP server, `llms.txt`
- [Prerequisites](#prerequisites) · [System Requirements](#system-requirements)
- [Available Ethereum Clients](#available-ethereum-clients) · [Client Selection Guide](#client-selection-guide)
- [MEV Solutions](#mev-solutions)
- [Sync and Configure](#sync-and-configure) · [Configuration Architecture](#configuration-architecture) · [Network-Specific Setup](#network-specific-setup)
- [RPC exposure: Nginx](#nginx-rpc-setup) · [Caddy](#caddy-web-server-alternative-to-nginx)
- [Security Features](#security-features) · [Troubleshooting](#troubleshooting)
- [Mission](#mission) · [Benefits](#benefits) · [Credits](#credits) · [Contact](#contact-for-questions--collaboration) · [More docs](#additional-documentation)

## Prerequisites

1. **Server Setup**: Cloud VPS with SSH key or local server
   - **Recommended specs**: 2-4+ TB SSD/NVMe, 16-64+ GB RAM, 4-8+ cores, Ubuntu 20+
   - **Bare metal VPS preferred** (cloud instances may not finish syncing)
   - **SSH setup**: Configure SSH keys and server access

2. **System Configuration**:
   - Set swraid 1 & swraidlevel 0 for full disk access
   - Note: SSH fingerprint changes after setup - remove from known_hosts

## Quickstart

### One-Liner Bootstrap (Recommended for fresh hosts)

```bash
curl -fsSL https://raw.githubusercontent.com/chimera-defi/eth2-quickstart/master/install.sh | sudo bash
```

- The bootstrap installer now auto-falls back to non-interactive defaults when run via a pipe.
- Force non-interactive explicitly:
```bash
curl -fsSL https://raw.githubusercontent.com/chimera-defi/eth2-quickstart/master/install.sh | sudo bash -s -- --non-interactive
```
- Force interactive TUI explicitly (requires a usable TTY):
```bash
curl -fsSL https://raw.githubusercontent.com/chimera-defi/eth2-quickstart/master/install.sh | sudo bash -s -- --interactive
```
- A pre-existing `ETH2_INSTALL_DIR` must be a root-owned, non-group/world-writable directory with no symlinked critical paths; otherwise the bootstrap refuses to reuse it.

After the wizard finishes it prints the generated Phase 1 and Phase 2 scripts. Complete the two-phase flow it generates:

```bash
cd ~/.eth2-quickstart
sudo ./install_phase1.sh
sudo reboot
# SSH back in as the new user (default: eth@<ip>)
cd ~/eth2-quickstart
./install_phase2.sh
```

### Unified Command Wrapper (Human + Agent Friendly)

Use one stable entrypoint for common workflows:

```bash
./scripts/eth2qs.sh help
./scripts/eth2qs.sh configure --non-interactive
./scripts/eth2qs.sh client-options --json
./scripts/eth2qs.sh phase1
./scripts/eth2qs.sh phase2
./scripts/eth2qs.sh monad-install
./scripts/eth2qs.sh doctor --json
./scripts/eth2qs.sh debug --json --service cl
./scripts/eth2qs.sh stats --json
./scripts/eth2qs.sh update-check --json
./scripts/eth2qs.sh monitor export --json
./scripts/eth2qs.sh repair
./scripts/eth2qs.sh restart --smart

# Validator management (full guide: docs/VALIDATOR_MANAGEMENT.md)
./scripts/eth2qs.sh validators --json --withdrawal-type 0x01 --min-balance 32
./scripts/eth2qs.sh validator-deploy --num-validators 1 --withdrawal-type 0x02 --withdrawal-address 0xYourAddr
./scripts/eth2qs.sh validator-exit
./scripts/eth2qs.sh validator-withdrawal-changes          # 0x00 -> 0x01 (BLS-to-execution)
./scripts/eth2qs.sh validator-manage --exit               # Voluntary exit for local validators
./scripts/eth2qs.sh validator-manage --consolidate        # EIP-7251 merge (0x01/0x02 source -> 0x02 target) or self-upgrade (0x01 -> 0x02)
```

Moving existing validators from 0x00 to 0x01 (and optionally 0x02): [step-by-step guide](docs/VALIDATOR_MANAGEMENT.md#moving-from-0x00-to-0x01-and-optionally-0x02).

For agent integrations, the published skill source lives at `skills/eth2-quickstart/` and is intended to be used inside an `eth2-quickstart` checkout.
The skill entrypoint is [`skills/eth2-quickstart/SKILL.md`](skills/eth2-quickstart/SKILL.md) and includes operator, sizing, safety, and improvement references for agent users.

### For External Agents

The skill is repo-aware: install it, then use it from inside an `eth2-quickstart` checkout.

```bash
git clone --depth 1 https://github.com/chimera-defi/eth2-quickstart.git
cd eth2-quickstart

# registry install (ClawHub) — not yet published, this does not work today
# clawhub install eth2-quickstart
```

- Raw-ingest fallback for agents that can load a text URL directly: [`llms.txt`](./llms.txt) and [`llms-full.txt`](./llms-full.txt)
- Codex fallback: `python ~/.codex/skills/.system/skill-installer/scripts/install-skill-from-github.py --repo chimera-defi/eth2-quickstart --path skills/eth2-quickstart`
- Native tool fallback for Claude Code / Codex via MCP: [`mcp_server/run_eth2qs_mcp.sh`](mcp_server/run_eth2qs_mcp.sh) and [`skills/eth2-quickstart/references/mcp.md`](skills/eth2-quickstart/references/mcp.md)
- Claude plugin packaging for local validation and marketplace-style install lives under [`.claude-plugin/`](./.claude-plugin/) and [`.claude/settings.json`](./.claude/settings.json)

MCP quickstart:

```bash
python3 -m pip install mcp
codex mcp add eth2-quickstart ./mcp_server/run_eth2qs_mcp.sh
# or: claude mcp add eth2-quickstart -- ./mcp_server/run_eth2qs_mcp.sh
# or: ./scripts/install_claude_eth2qs_mcp.sh
```

The MCP server can expose the core lifecycle directly: Phase 1 hardening, Phase 2 Ethereum client install, planner-driven install, health checks, logs, and safe cleanup.
- For machine-readable client names and tested presets, use `./scripts/eth2qs.sh client-options --json`.
- For machine-readable monitoring, issue classification, and repair previews, use `./scripts/eth2qs.sh stats --json`.
- For structured per-service RCA, use `./scripts/eth2qs.sh debug --json --service <name>`.
- For software freshness and repo drift, use `./scripts/eth2qs.sh update-check --json`.
- For a compact bot/dashboard summary, use `./scripts/eth2qs.sh monitor export --json`.
- For a bounded auto-repair preview/apply path, use `./scripts/eth2qs.sh repair` and `./scripts/eth2qs.sh repair --apply --confirm`.
- For validator inventory + filtering from an agent, use the read-only MCP tool `eth2qs_validators` (filters: `min_balance`/`max_balance` ETH, `withdrawal_type` 0x00/0x01/0x02, `status`). Funds-affecting operations (exit, withdrawal-credential change, consolidation, validator creation, deploy) are exposed read-only via `eth2qs_validator_op_preview`, which returns the exact node CLI command to run — they are **never executed via MCP**. Run those on the node CLI (they prompt for confirmation). Full guide: [`docs/VALIDATOR_MANAGEMENT.md`](docs/VALIDATOR_MANAGEMENT.md).
- For the command surface and safety rules, start with [`skills/eth2-quickstart/SKILL.md`](skills/eth2-quickstart/SKILL.md)

This is a repo-backed operations skill, not a standalone blockchain package.

### Installation

Before setup, add your SSH key from your local machine and check that you can sign in with it (required: setup disables password login, so this prevents lockout):

```bash
ssh-copy-id root@<your-server-ip>
```

Then download the project and run the first setup phase on the server.

1. **Download and prepare**:
   ```bash
   git clone https://github.com/chimera-defi/eth2-quickstart
   cd eth2-quickstart
   chmod +x run_1.sh
   ```

2. **Run server setup** (as root):
   ```bash
   ./run_1.sh
   ```
   **Read through scripts first** to make sure you understand what is happening and it's correct. It can bork your server.
   
   - Upgrades Ubuntu and programs
   - Sets up firewalls and security hardening
   - Snort IDS profile (enabled by default; disable via `ENABLE_SNORT=false` in `config/user_config.env`)
   - CVE-2026-98432 interim mitigation: MPTCP off, IPv4-options TCP drop, `GODEBUG=multipathtcp=0` (disable via `ENABLE_CVE_2026_98432_MITIGATION=false`; see [docs/SECURITY_GUIDE.md](docs/SECURITY_GUIDE.md#cve-2026-98432-interim-mitigation))
   - Creates non-root user (SSH key-only, migrates root's keys)
   - Installs required programs

3. **Reboot and configure**:
   ```bash
   sudo reboot
   # Login as new user (default: eth@ip)
   ```

4. **Configure and install clients**:
   - Edit `exports.sh` with your settings
   - Run `./install/utils/select_clients.sh` for recommendations
   - Run `./run_2.sh` or install clients manually

5. **Start services**:
   ```bash
   ./install/utils/start.sh
   ./install/utils/stats.sh
   ```

### Service Unit Names (Canonical)

Core units (installed by execution/consensus scripts):
- `eth1.service` (execution client)
- `cl.service` (consensus beacon node)
- `validator.service` (validator client)

MEV units (installed based on selection):
- `mev.service` (MEV-Boost)
- `commit-boost-pbs.service` (Commit-Boost PBS)
- `commit-boost-signer.service` (Commit-Boost signer)
- `ethgas.service` (optional, requires Commit-Boost)

Web units (optional):
- `nginx.service` (Nginx reverse proxy)
- `caddy.service` (Caddy reverse proxy)

## Sync and Configure

1. **Prysm checkpoint sync is configured by default in this repo**:
   - `install/consensus/prysm.sh` writes both:
     - `checkpoint-sync-url: $PRYSM_CPURL`
     - `genesis-beacon-api-url: $PRYSM_CPURL`
   - This means initial beacon sync starts from a trusted checkpoint URL instead of syncing from genesis.

2. **Set up validator** using Prysm documentation:
   - Create `~/secrets/pass.txt` with your wallet password (the generated Prysm validator config sets `wallet-password-file: $HOME/secrets/pass.txt`)
   - Follow: https://docs.prylabs.network/docs/install/install-with-script#step-5-run-a-validator-using-prysm

3. **Geth sync timing**: Benchmark is 1-3 days running in the background

4. **MEV Setup**: Configure MEV solution for validator rewards (see [MEV Solutions](#mev-solutions) below)

## MEV Solutions

This project supports three MEV (Maximal Extractable Value) solutions. **Choose ONE base solution** (MEV-Boost OR Commit-Boost):

| Solution | Type | Best For | Install Script |
|----------|------|----------|----------------|
| **MEV-Boost** | Standard | Most users (stable, proven) | `install_mev_boost.sh` |
| **Commit-Boost** | Advanced | Preconfirmations, modular features | `install_commit_boost.sh` |
| **ETHGas** | Add-on | Preconfirmation revenue (requires Commit-Boost) | `install_ethgas.sh` |

⚠️ **IMPORTANT**: MEV-Boost and Commit-Boost are **mutually exclusive** - choose ONE, not both!

### Quick MEV Setup

**Option A - Standard (RECOMMENDED):**
```bash
cd install/mev
./install_mev_boost.sh
sudo systemctl start mev
```

**Option B - Advanced (with preconfirmations):**
```bash
cd install/mev
./install_commit_boost.sh
./install_ethgas.sh  # Optional
sudo systemctl start commit-boost-pbs commit-boost-signer
sudo systemctl start ethgas  # If installed
```

### MEV Port Reference
| Service | Port |
|---------|------|
| MEV-Boost | 18550 |
| Commit-Boost PBS | 18550 (drop-in) |
| Commit-Boost Signer | 20000 |
| ETHGas | 18552 |

For detailed MEV setup, see [docs/MEV_GUIDE.md](docs/MEV_GUIDE.md).

## Available Ethereum Clients

### Execution Clients (ETH1)
| Client | Language | Description | Best For | Install Script |
|--------|----------|-------------|----------|----------------|
| **Geth** | Go | Original Go implementation, most stable | Beginners, stability | `geth.sh` |
| **Erigon** | Go | Re-architected for efficiency | Performance, fast sync | `erigon.sh` |
| **Reth** | Rust | Modern Rust implementation | Performance, modularity | `reth.sh` |
| **Nethermind** | C# | Enterprise-focused .NET client | Enterprise, advanced features | `nethermind.sh` |
| **Besu** | Java | Apache 2.0 licensed, enterprise-ready | Private networks, compliance | `besu.sh` |
| **Nimbus-eth1** | Nim | Lightweight, resource efficient | Raspberry Pi, low resources | `nimbus_eth1.sh` |
| **Ethrex** | Rust | Experimental Rust execution client | Testing, client diversity | `ethrex.sh` |

### Consensus Clients (ETH2)
| Client | Language | Description | Best For | Install Script |
|--------|----------|-------------|----------|----------------|
| **Prysm** | Go | Well-documented, reliable | Beginners, documentation | `prysm.sh` |
| **Lighthouse** | Rust | Security-focused, high performance | Performance, security | `lighthouse.sh` |
| **Teku** | Java | ConsenSys-developed, enterprise features | Institutional, monitoring | `teku.sh` |
| **Nimbus** | Nim | Lightweight, resource efficient | Raspberry Pi, low resources | `nimbus.sh` |
| **Lodestar** | TypeScript | Developer-friendly, modern | Development, TypeScript devs | `lodestar.sh` |
| **Grandine** | Rust | High-performance, cutting-edge | Advanced users, performance | `grandine.sh` |

## Configuration Architecture

### Configuration Conventions
1. **Centralized Variables**: All client-specific settings are defined in `exports.sh`
2. **Template + Custom Pattern**: Each client has base template configs and custom variable overlays
3. **Directory Structure**: Each client has its own config directory (e.g., `teku/`, `nimbus/`)
4. **Merge Strategy**: Install scripts combine base templates with user-specific variables

### Configuration Flow
```
exports.sh → Base Template + Custom Variables → Final Client Config
```

### Example Structure
```
├── exports.sh                    # All configuration variables
├── configs/
│   └── teku/
│       ├── teku_beacon_base.yaml     # Base beacon config template
│       └── teku_validator_base.yaml  # Base validator config template
└── install/consensus/teku.sh     # Merges base + custom configs
```

### Key Variables in exports.sh
- **User settings**: Email, domain, fee recipient, graffiti
- **Network settings**: Peers, ports, relay URLs
- **Client settings**: Cache sizes, sync modes, features
- **Client-specific**: `NETHERMIND_CACHE`, `BESU_CACHE`, `TEKU_CACHE`, etc.

## Client Selection Guide

### For Beginners
- **Execution**: Geth (stable, well-documented)
- **Consensus**: Prysm (user-friendly, good documentation)

### For Performance
- **Execution**: Reth or Erigon (fast sync, low resource usage)
- **Consensus**: Lighthouse (fast, efficient)

### For Enterprise
- **Execution**: Besu, Nethermind, or Nimbus-eth1 (enterprise features or lightweight)
- **Consensus**: Teku (monitoring, enterprise support)

### For Resource-Constrained
- **Execution**: Erigon (low memory usage)
- **Consensus**: Nimbus (lightweight)

## System Requirements

### System Requirements by Client

| Resource | Minimum | Recommended | Notes |
|----------|---------|-------------|-------|
| **CPU** | 4 cores | 8+ cores | More cores help with sync |
| **RAM** | 16GB | 32GB+ | Nimbus can run on 8GB |
| **Storage** | 2TB SSD | 4TB NVMe | Fast storage crucial |
| **Network** | Stable broadband | Unlimited data | Avoid metered connections |

### Client-Specific Requirements
- **Geth**: 16 GB RAM, 2 TB SSD
- **Erigon**: 8 GB RAM, 1 TB SSD  
- **Reth**: 16 GB RAM, 2 TB SSD
- **Nimbus-eth1**: 4 GB RAM, 500 GB SSD (lightweight)
- **Prysm**: 8 GB RAM, 1 TB SSD
- **Lighthouse**: 4 GB RAM, 1 TB SSD

## Nginx RPC Setup

Setup a secure uncensored outward facing Ethereum RPC for you and your friends! It's been faster than Infura/Alchemy etc for me. Need an endpoint right now? See [RPC endpoints](docs/RPC_ENDPOINTS.md).

### Basic Setup
```bash
./install/web/install_nginx.sh
./install/ssl/install_acme_ssl.sh
```

### Verify RPC Endpoint
```bash
# Test locally
curl -X POST http://$(curl -s v4.ident.me)/rpc --data '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":32}' -H 'Content-Type: application/json'

# Test with domain (replace with your domain)
curl -X POST https://yourdomain.com/rpc --data '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":32}' -H 'Content-Type: application/json'
```

### Domain Setup (Optional)
1. **Get a domain**: e.g., via Namecheap
2. **Setup DNS**: Point A record to your server's public IP
3. **Configure Nginx**: Handle requests and provide RPC

### SSL Options
- **ACME.sh**: `./install/ssl/install_acme_ssl.sh` (recommended)
- **Certbot**: `./install/ssl/install_ssl_certbot.sh`

## Caddy Web Server (Alternative to Nginx)

Caddy is a modern web server with automatic HTTPS, built-in security features, and easier configuration than Nginx.

### Basic Setup
```bash
# Install Caddy with automatic HTTPS
cd install/web
sudo ./install_caddy.sh

# Or install with manual SSL certificates
sudo ./install_caddy_ssl.sh
```

### Caddy Features
- **Automatic HTTPS**: Built-in Let's Encrypt integration
- **HTTP/2 and HTTP/3**: Modern protocol support
- **Security Headers**: Comprehensive security by default
- **Rate Limiting**: Batteries-included (installer bootstraps Caddy with `rate_limit` module by default)
- **Fail2ban Jails**: Default spam/429 ban rules for Caddy access logs
- **Easy Configuration**: Simple Caddyfile syntax
- **Security Hardening**: `sudo ./install/security/caddy_harden.sh` for enhanced security
- **Shared Edge Policy**: Nginx + Caddy route/hardening policy is generated from `install/web/proxy_config_renderer.sh`

### Shared Edge Tuning (Nginx + Caddy)
Override in `config/user_config.env` when needed:
- `EDGE_RPC_UPSTREAMS` / `EDGE_WS_UPSTREAMS`: comma-separated upstream backends (for fanout/failover).
- `EDGE_LB_POLICY`: `least_conn` or `ip_hash`.
- `EDGE_UPSTREAM_KEEPALIVE`: upstream keepalive pool size.
- `EDGE_DNS_RESOLVER`: resolver list for hostname upstreams in Nginx (`resolve` mode).
- `EDGE_ENABLE_COMPRESSION`: shared response compression toggle.
- `EDGE_ENABLE_METRICS` + `EDGE_METRICS_PATH`: local-only metrics endpoint toggle/path (enabled by default).
- `EDGE_TRUSTED_PROXIES`: trusted proxy CIDRs for forwarded client IP handling.
- `EDGE_*_RATE_LIMIT_RPM` (`EDGE_RPC_RATE_LIMIT_RPM`, `EDGE_WS_RATE_LIMIT_RPM`, `EDGE_GENERAL_RATE_LIMIT_RPM`): shared anti-abuse rate limits used by both Nginx + Caddy renders.
- `EDGE_*_BURST` (`EDGE_RPC_BURST`, `EDGE_WS_BURST`) + `EDGE_*_CONN_LIMIT_PER_IP` (`EDGE_RPC_CONN_LIMIT_PER_IP`, `EDGE_WS_CONN_LIMIT_PER_IP`): shared burst/connection ceilings for Nginx request shaping.
- `EDGE_RPC_CACHE_MIN_USES`: Nginx RPC cache threshold.
- `CADDY_LB_*`: Caddy retry/failover tuning (`CADDY_LB_RETRIES`, `CADDY_LB_TRY_DURATION`, `CADDY_LB_TRY_INTERVAL`, `CADDY_FAIL_DURATION`, `CADDY_MAX_FAILS`).
- `CADDY_ENSURE_MODULES` + `CADDY_REQUIRED_MODULES` + `CADDY_REQUIRED_PACKAGES`: Caddy installer module bootstrap controls (default ensures `http.handlers.rate_limit,dns.providers.cloudflare` via `github.com/mholt/caddy-ratelimit,github.com/caddy-dns/cloudflare`).
- `CADDY_INSTALL_ENFORCE_RATE_LIMIT`: force `install_caddy.sh` to fail if rate-limiting cannot be enabled (default `true`).
- `CADDY_REQUIRE_RATE_LIMIT` / `CADDY_REQUIRE_DNS_CHALLENGE`: strict mode flags to fail render/install when required Caddy capabilities are unavailable.

### Test Caddy Installation
Testing helpers were removed. Use:
```bash
bash ./test/validate_review_guardrails.sh
bash ./test/validate_nginx_config.sh
bash ./test/validate_caddy_config.sh
sudo caddy validate --config /etc/caddy/Caddyfile
```

### Caddy vs Nginx
| Feature | Caddy | Nginx |
|---------|-------|-------|
| Configuration | Simple Caddyfile | Complex nginx.conf |
| HTTPS | Automatic | Manual setup |
| Security | Built-in headers | Manual configuration |
| Rate Limiting | Enabled by default via installer-bundled `rate_limit` module | Built-in (`limit_req`/`limit_conn`) |
| HTTP/3 | Native support | Requires modules |

For detailed Caddy setup instructions, see [Caddy Installation Guide](docs/CADDY_INSTALLATION.md).

### Features
- **RPC/WS endpoints**: Secure access to Ethereum node
- **SSL/TLS**: Automatic certificate management
- **Rate limiting**: Abuse protection enabled by default for both Caddy and Nginx

## Security Features

### Network Security
- **Firewall**: UFW with comprehensive rules
- **Fail2ban**: Protection against brute force attacks
- **Localhost binding**: Node services bind to `127.0.0.1` by default; only the optional Nginx/Caddy edge is exposed

### File Security
- **Secure permissions**: Configuration files (600), directories (700)
- **Input validation**: Comprehensive validation functions
- **Error handling**: Sanitized error messages

### Monitoring
- **Security monitoring**: Real-time threat detection
- **Process monitoring**: Suspicious activity detection
- **Log management**: Automated log rotation and analysis

## Troubleshooting

### Common Issues
1. **Services not starting**: Check logs with `journalctl -u service_name`
2. **Sync issues**: Verify network connectivity and client status
3. **Permission errors**: Ensure proper file ownership and permissions
4. **Port conflicts**: Check for conflicting services

### Client-Specific Issues

#### Execution Clients
- **Geth**: Most stable, check for port conflicts on 8545, 8546, 30303
- **Erigon**: Requires more RAM during sync, check `config.yaml` settings
- **Reth**: Startup or sync issues? Check `journalctl -u eth1` and confirm the host meets the disk/RAM requirements (the installer uses prebuilt release binaries)
- **Nethermind**: .NET runtime issues? Check .NET installation
- **Besu**: Java heap size issues? Adjust memory settings in config
- **Nimbus-eth1**: Installed from the latest GitHub release archive; if the download fails, check the upstream release assets

#### Consensus Clients
- **Prysm**: Checkpoint sync failing? Update `PRYSM_CPURL` in `exports.sh`
- **Lighthouse**: Sync or startup issues? Check the checkpoint-sync URL and `journalctl -u cl` (the installer uses prebuilt release binaries)
- **Teku**: Java out of memory? Increase heap size in service file
- **Nimbus**: Resource constraints? It's designed for low-resource systems
- **Lodestar**: Installed as a prebuilt binary (no Node.js required); check `journalctl -u cl` if it fails to start
- **Grandine**: Very new client, check official docs for latest updates

### Getting Help
1. Check service logs: `journalctl -u service_name -f`
2. Verify configuration: `./docs/verify_security.sh`
3. Review documentation: `docs/` directory
4. Check system requirements

## Network-Specific Setup

### Testnet Usage (e.g., Sepolia, Hoodi)
Before running client install scripts, modify configurations:
- Update checkpoint URLs in `exports.sh`
- Add network flags (e.g., `--sepolia`, `--hoodi`) to client commands
- Ensure testnet-specific genesis and checkpoint files

### Mainnet Optimization
- Enable checkpoint sync for faster initial sync
- Configure MEV-Boost with multiple relays
- Set appropriate cache sizes based on available RAM
- Use fast NVMe storage for better performance

## Mission

We try to set up guidelines to quickly, safely and securely set up Ethereum validator-capable
nodes on a cloud VPS or bare metal server.

The goal is to allow sovereign individuals to set up independent validators, and validating
services, easily — on their own hardware, in their own location, safe from government overreach
and censorship. And by using a VPS, they can offer a censorship-resistant RPC node to their
fellow etherians. (Do you really want to open up an RPC node on your home wifi for the world to
use?)

## Benefits

- **Client diversity**: 7 execution × 6 consensus clients, with guided selection and recommendations
- **Security**: comprehensive OS hardening, firewall, fail2ban, and monitoring out of the box
- **Automation**: streamlined installation, configuration, and updates
- **MEV integration**: MEV-Boost or Commit-Boost for validator rewards
- **Uncensored RPC**: run your own endpoint (faster than Infura/Alchemy!), with infra-provider-friendly firewall defaults

## Credits

This was made possible by the great guides written by Someresat and coincashew.    

Additionally, the beacon checkpoint states have been made available by Sharedstake.org and the servers run for its community.   

**Someresat**: https://someresat.medium.com/guide-to-staking-on-ethereum-ubuntu-prysm-581fb1969460?utm_source=substack&utm_medium=email

**Coincashew**: https://www.coincashew.com/coins/overview-eth/guide-or-how-to-setup-a-validator-on-eth2-mainnet/part-i-installation/installing-execution-client

**Sharedstake.org**: https://Sharedstake.org  
**Sharedtools.org**: https://sharedtools.org

## Contact for questions / collaboration

**hello@chimericlabs.xyz**

**Twitter**: https://twitter.com/chimeradefi

**Issues**: [GitHub Issues](https://github.com/chimera-defi/eth2-quickstart/issues)  
**Discussions**: [GitHub Discussions](https://github.com/chimera-defi/eth2-quickstart/discussions)

## License

[MIT](LICENSE).

## Additional Documentation

- Canonical docs index: [docs/README.md](docs/README.md)
- Current status and open gaps: [docs/STATUS.md](docs/STATUS.md)
- Script reference: [docs/SCRIPTS.md](docs/SCRIPTS.md)
- Agent skill listing copy: [docs/AGENT_SKILL_LISTING.md](docs/AGENT_SKILL_LISTING.md)
- Frontend docs: [docs/FRONTEND.md](docs/FRONTEND.md) and [frontend/README.md](frontend/README.md)
- Session continuity and follow-ups: [docs/agent-handoff.md](docs/agent-handoff.md)
- Common functions reference: [docs/COMMON_FUNCTIONS_REFERENCE.md](docs/COMMON_FUNCTIONS_REFERENCE.md)
