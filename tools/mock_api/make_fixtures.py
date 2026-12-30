#!/usr/bin/env python3
"""Writes test/fixtures/freedoom/*.json: envelopes signed with the mock key
for the Dart tests. Deterministic (Ed25519 is), so reruns give the same files.

Run from the repository root: python3 tools/mock_api/make_fixtures.py
"""

import hashlib
import json
from pathlib import Path

from server import NET_MAP, PROBE, sample_xray
from signing import envelope

OUT = Path(__file__).resolve().parents[2] / "test/fixtures/freedoom"
OTHER_SEED = hashlib.sha256(b"some other key").digest()


def write(name, value):
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / name).write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


config = {
    "hwid": "a1b2c3d4e5f60718293a4b5c6d7e8f90",
    "scope": "device",
    "link_n": None,
    "issued_at": "2026-12-13T00:00:00Z",
    "expires_at": "2026-12-20T00:00:00Z",
    "sub_status": "active",
    "xray": sample_xray(2),
}
endpoints = {
    "api": ["https://api.freedoomnetwork.org", "https://api2.freedoomnetwork.org"],
    "subscription": ["https://panel.freedoomnetwork.org/api/sub/"],
    "site": ["https://freedoomvpn.org"],
    "issued_at": "2026-12-14T00:00:00Z",
}

good = envelope(config)
write("config_signed.json", good)
tampered = dict(good)
tampered["payload"] = envelope(dict(config, hwid="ffffffffffffffffffffffffffffffff"))["payload"]
write("config_tampered.json", tampered)
write("config_other_key.json", envelope(config, seed=OTHER_SEED))
write("config_unknown_kid.json", envelope(config, kid="k9"))
write("endpoints_signed.json", envelope(endpoints))
write("probe_signed.json", envelope(PROBE))
write("probe_other_key.json", envelope(PROBE, seed=OTHER_SEED))
write("net_map_settings_signed.json", envelope(dict(NET_MAP, min_devices=2)))
write("net_map_answer.json", envelope({
    "scope": "mobile:25001:12345",
    "generated_at": "2026-12-27T10:00:00Z",
    "ttl_s": 300,
    "nodes": [
        {"remarks": "UK_REALITY", "group": "foreign", "protocol": "vless/tcp/reality", "state": "ok", "last_ok_at": "2026-12-27T09:58:00Z", "devices": 3},
        {"remarks": "NL_XHTTP", "group": "foreign", "protocol": "vless/xhttp/reality", "state": "blocked", "last_ok_at": None, "devices": 2},
    ],
    "protocol_order": ["vless/tcp/reality", "vless/xhttp/reality"],
}))
# OpenAPI 0.13: the daily report pass inside the net_map payload.
write("net_map_with_ticket_signed.json", envelope(dict(NET_MAP, report_ticket="rt_in_map", report_ticket_expires_at="2026-12-31T00:00:00Z")))
write("net_map_other_key.json", envelope({"scope": "wifi:AS1", "generated_at": "2026-12-27T10:00:00Z", "nodes": []}, seed=OTHER_SEED))
print("fixtures written to", OUT)
