#!/usr/bin/env python3
"""Mock devnet for the eth2qs rehearsal: beacon REST (:19000) + execution RPC (:19001).
Stateful: POSTed BLS changes flip credentials 0x00 -> 0x01; consolidation txs are logged.
MOCK_CHAIN_EL_HOST/MOCK_CHAIN_EL_PORT override the EL listener; MOCK_CHAIN_EL_ONLY=1 runs EL alone."""

import json
import os
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ADDR = "71c7656ec7ab88b098defb751b7401b5f6d8976f"
VALS = {  # index -> [pubkey, creds]
    100: ["0x" + "abc1" + "0" * 91 + "1", "0x00" + "11" * 31],
    101: ["0x" + "abc2" + "0" * 91 + "2", "0x00" + "22" * 31],
    102: ["0x" + "abc3" + "0" * 91 + "3", "0x00" + "33" * 31],
}
ADDR_CODE = {"0x" + ADDR: "0x"}  # EOA
state_log = sys.argv[1]


def vobj(i):
    pk, c = VALS[i][:2]
    return {
        "index": str(i),
        "balance": "32000000000",
        "status": "active_exiting" if len(VALS[i]) > 2 else "active_ongoing",
        "validator": {
            "pubkey": pk,
            "withdrawal_credentials": c,
            "effective_balance": "32000000000",
            "slashed": False,
            "activation_epoch": "0",
            "exit_epoch": "18446744073709551615",
        },
    }


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, obj, code=200):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)


class Beacon(H):
    def do_GET(self):
        p = self.path
        if p.startswith("/eth/v1/node/health"):
            return self.send({}, 200)
        if "/validators" in p and "id=" in p:
            ids = p.split("id=")[1].split("&")[0].split(",")
            out = [vobj(i) for i in VALS if str(i) in ids or VALS[i][0] in ids]
            return self.send({"data": out})
        if "/validators" in p:
            return self.send({"data": [vobj(i) for i in VALS]})
        if "bls_to_execution_changes" in p:
            return self.send({"data": []})
        if "/config/spec" in p:
            return self.send(
                {"data": {"SLOTS_PER_EPOCH": "32", "SHARD_COMMITTEE_PERIOD": "256", "SECONDS_PER_SLOT": "12"}}
            )
        if "/headers/head" in p:
            return self.send({"data": {"header": {"message": {"slot": "32000"}}}})
        if "/pending_partial_withdrawals" in p:
            return self.send({"data": []})
        self.send({"message": "not found"}, 404)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(n) or b"[]")
        if self.path == "/__consolidate":  # called by the fake cast: src/tgt pubkeys of the tx calldata
            src, tgt = body["src"], body["tgt"]
            for i, v in VALS.items():
                if v[0] == src and src == tgt:
                    v[1] = "0x02" + v[1][4:]
                elif v[0] == src:
                    v.append("exiting")
            open(state_log, "a").write("consolidation %s -> %s\n" % (src[:10], tgt[:10]))
            return self.send({})
        if "bls_to_execution_changes" in self.path:
            for m in body:
                i = int(m["message"]["validator_index"])
                addr = m["message"]["to_execution_address"][2:].lower()
                VALS[i][1] = "0x01" + "00" * 11 + addr
            open(state_log, "a").write(
                "bls_change " + json.dumps([m["message"]["validator_index"] for m in body]) + "\n"
            )
            return self.send({}, 200)
        self.send({"message": "not found"}, 404)


class EL(H):
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        r = json.loads(self.rfile.read(n))
        m = r["method"]
        p = r.get("params", [])
        res = "0x0"
        if m == "eth_chainId":
            res = "0x1"
        elif m == "eth_getCode":
            res = ADDR_CODE.get(str(p[0]).lower(), "0x")
        elif m == "eth_call":
            res = "0x38d7ea4c68000"  # fee: 0.001 ETH
        if m == "eth_call":
            open(state_log, "a").write("fee_call " + json.dumps(p[0].get("to")) + "\n")
        self.send({"jsonrpc": "2.0", "id": r.get("id", 1), "result": res})


el_host = os.environ.get("MOCK_CHAIN_EL_HOST", "127.0.0.1")
el_port = int(os.environ.get("MOCK_CHAIN_EL_PORT", "19001"))
el_only = os.environ.get("MOCK_CHAIN_EL_ONLY") == "1"
server_specs = ((el_host, el_port, EL),)
if not el_only:
    beacon_port = int(os.environ.get("MOCK_CHAIN_BEACON_PORT", "19000"))
    server_specs = (("127.0.0.1", beacon_port, Beacon),) + server_specs

servers = []
try:
    for host, port, h in server_specs:
        servers.append(ThreadingHTTPServer((host, port), h))
except OSError as e:
    print(f"mock_chain: bind failed: {e}", file=sys.stderr)
    for srv in servers:
        srv.server_close()
    sys.exit(1)
for srv in servers:
    threading.Thread(target=srv.serve_forever, daemon=True).start()
threading.Event().wait()
