### End-to-end workflow

1) Provision and access the host
- Ubuntu 20.04+ with a public SSH key
- SSH as root

2) Clone and prepare
```bash
git clone https://github.com/chimera-defi/eth2-quickstart
cd eth2-quickstart
chmod +x run_1.sh run_2.sh
```

3) Stage 1: Harden and base setup (root)
```bash
# IMPORTANT: Add your SSH key to root first: ssh-copy-id root@<server>
# run_1 migrates root's keys to LOGIN_UNAME — no keys = lockout risk
./run_1.sh
# Review handoff info, then:
sudo reboot
```

4) Configure environment (non-root user)
```bash
ssh LOGIN_UNAME@<server-ip>
nano exports.sh
# Update: SERVER_NAME, GRAFITTI, PRYSM_CPURL (optional), MAX_PEERS, MEV_RELAYS (optional)
# Required: FEE_RECIPIENT (0x + 40 hex, non-zero) in config/user_config.env; no default is provided
```

5) Stage 2: Install clients and services
```bash
./run_2.sh
```

6) Start services and verify
```bash
sudo systemctl start eth1 cl validator mev
sudo systemctl status eth1 cl validator mev --no-pager
./install/utils/stats.sh
```

7) Optional: Public RPC with Nginx + SSL
```bash
./install/web/install_nginx.sh                  # HTTP only, local testing
# or, with SSL (run as root via sudo su):
./install/ssl/install_acme_ssl.sh               # Preferred (acme.sh)
# or
./install/ssl/install_ssl_certbot.sh            # Certbot manual DNS
```
Test locally:
```bash
curl -X POST http://$(curl -s v4.ident.me)/rpc \
  -H 'Content-Type: application/json' \
  --data '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":1}'
```

8) Sync tips
- Prysm checkpoint sync is configured via `prysm_beacon_conf.yaml` from `PRYSM_CPURL`
- On first boot, Prysm uses checkpoint sync origin data, then continues normal sync/backfill behavior

9) Routine operations
- Start/stop: `sudo systemctl [start|stop|restart|status] eth1 cl validator mev`
- Refresh all: `./install/utils/refresh.sh`
- Update stack: `./install/utils/update.sh`

10) Security verification
- Run security verification: `./docs/verify_security.sh`
- Test security implementations: `./test_security_fixes.sh`
- Monitor security logs: `sudo tail -f /var/log/security_monitor.log`
- Check AIDE logs: `sudo tail -f /var/log/aide_check.log`

11) Security reminders
- Keep `jwt.hex` private; Engine API must not be exposed publicly
- UFW denies inbound 8545/8551 by default; expose RPC only via Nginx if needed
- Consider disabling root SSH login after confirming stability
- All services bind to localhost only for security

12) Teardown (development/testing cleanup)
After a testing session, always run teardown before stepping away. Skipping this leaves
services consuming CPU (100-300%), RAM (20-50 GB), and accumulating chain data (1+ TB/month).

```bash
# Preview what will be removed (no changes made)
./install/utils/teardown.sh --dry-run

# Full teardown: stop services, kill orphaned processes, remove unit files, purge data
./install/utils/teardown.sh --confirm

# Also reclaim Docker build cache and dangling test images (~15-30 GB typical)
docker system prune -f
```

What teardown cleans up:
- All Ethereum systemd services (eth1, cl, validator, mev, commit-boost*)
- Any orphaned client processes not under systemd (erigon, prysm, lighthouse, etc.)
- Systemd unit files from /etc/systemd/system/
- All chain data directories (each client stores 4-1200 GB depending on sync progress)
- Validator keys and secrets in ~/secrets/ are always preserved
