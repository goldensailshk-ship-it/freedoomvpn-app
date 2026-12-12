"""Signed envelopes in the agreed format (12.12.2026):
{"v": 1, "kid": "...", "payload": "<base64url>", "sig": "<base64url>"}.
"""

import base64
import hashlib
import json

from ed25519_sign import public_key, sign

# Published test key. The app accepts it only in builds made with
# --dart-define=FREEDOOM_MOCK_API=true (lib/core/freedoom/signing_keys.dart).
MOCK_KID = "mock"
MOCK_SEED = hashlib.sha256(b"freedoomvpn mock api signing key - test only").digest()
MOCK_PUBLIC_KEY_HEX = public_key(MOCK_SEED).hex()


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def envelope(payload: dict, seed: bytes = MOCK_SEED, kid: str = MOCK_KID) -> dict:
    raw = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    return {"v": 1, "kid": kid, "payload": b64url(raw), "sig": b64url(sign(seed, raw))}
