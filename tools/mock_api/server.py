#!/usr/bin/env python3
"""FreedoomVPN mock API for app development before the backend exists.

Standard library only. Implements the /api/v1 endpoints the app uses (section
5 of the spec and the notes of 12-13.12.2026) with in-memory state and the
published test signing key (signing.py). Not for production.

Run:  python3 tools/mock_api/server.py --port 8080
App:  build with --dart-define=FREEDOOM_MOCK_API=true and point it to the
      mock address.

Test controls (not part of the real API), under /mock:
  POST /mock/telegram/confirm {"login_id": "...", "result": "extended" |
       "used" | "one_device" | "none", "days": 4}   confirm a Telegram login
  POST /mock/telegram/deny    {"login_id": "..."}
  POST /mock/state            {"sub_status": "active" | "paused" | "expired",
       "trial_days": 2, "payments_enabled": false}

Map of working servers (answer of the main chat, 27.12.2026): GET /app/config
gives a daily `report_ticket` and the signed `net_map` thresholds;
POST /app/probe-report (with X-Report-Ticket) feeds GET /app/net-map. The
Wi-Fi provider is the request IP's ASN on the real backend; here it is
MOCK_ASN ("AS0" by default).
"""

import argparse
import hashlib
import hmac
import json
import os
import secrets
import threading
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

from signing import envelope

PREFIX = "/api/v1"
EMAIL_CODE = "123456"
ACCESS_CODE = "FAMILY-0001"
SUB_PREFIX = "https://panel.freedoomnetwork.org/api/sub/"


def now():
    return datetime.now(timezone.utc).replace(microsecond=0)


def iso(moment):
    return moment.isoformat().replace("+00:00", "Z")


def mode_payload():
    country = os.environ.get("MOCK_COUNTRY", "RU").strip().upper() or None
    return {
        "country": country,
        "country_stable_minutes": 30,
        "ask_interval_hours": 24,
    }


def sample_xray(n_nodes=3, ru_nodes=0):
    """Remnawave-like Xray JSON array: one config per node (host).

    The backend marks each node with "group": "ru" for hosts tagged RUS in
    the panel, otherwise "foreign" (owner decision of 17.12.2026). The last
    ru_nodes nodes are Russian.
    """
    configs = []
    for i in range(1, n_nodes + 1):
        russian = i > n_nodes - ru_nodes
        configs.append(
            {
                "remarks": f"🇷🇺 Mock RU node {i}" if russian else f"🇩🇪 Mock node {i}",
                "group": "ru" if russian else "foreign",
                "outbounds": [
                    {
                        "tag": "proxy",
                        "protocol": "vless",
                        "settings": {
                            "vnext": [
                                {
                                    "address": f"n{i}.example.invalid",
                                    "port": 443,
                                    "users": [
                                        {
                                            "id": "00000000-0000-4000-8000-00000000000" + str(i),
                                            "encryption": "none",
                                            "flow": "xtls-rprx-vision",
                                        }
                                    ],
                                }
                            ]
                        },
                        "streamSettings": {"network": "raw", "security": "reality"},
                    },
                    {"tag": "direct", "protocol": "freedom"},
                    {"tag": "block", "protocol": "blackhole"},
                ],
                "routing": {
                    "rules": [
                        {"type": "field", "ip": ["geoip:private"], "outboundTag": "direct"},
                        {"type": "field", "protocol": ["bittorrent"], "outboundTag": "block"},
                    ]
                },
                "dns": {"servers": ["1.1.1.1"]},
            }
        )
    return configs


# Thresholds of the map of working servers (owner, 27.12.2026), signed.
NET_MAP = {"ok_minutes": 15, "fail_minutes": 30, "stale_minutes": 60, "min_devices": 1}
TICKET_SECRET = b"mock-report-ticket"
TICKET_HOURS = 24


def make_ticket(moment):
    """A random string signed by the server, bound to nothing (24 h)."""
    body = secrets.token_urlsafe(12) + "." + str(int(moment.timestamp()))
    sig = hmac.new(TICKET_SECRET, body.encode(), hashlib.sha256).hexdigest()[:16]
    return "rt_" + body + "." + sig


def ticket_ok(ticket, moment):
    if not isinstance(ticket, str) or not ticket.startswith("rt_"):
        return False
    try:
        rand, issued, sig = ticket[3:].split(".")
        good = hmac.new(TICKET_SECRET, (rand + "." + issued).encode(), hashlib.sha256).hexdigest()[:16]
        age = moment.timestamp() - int(issued)
    except ValueError:
        return False
    return hmac.compare_digest(sig, good) and 0 <= age <= TICKET_HOURS * 3600


def scope_of(net, mcc_mnc=None, zone=None):
    if net == "mobile" and mcc_mnc:
        return "mobile:" + mcc_mnc + (":" + zone if zone else "")
    if net == "wifi":
        return "wifi:" + (os.environ.get("MOCK_ASN", "AS0").strip() or "AS0")
    return None


class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.trial_days = 2
        self.payments_enabled = False
        self.sub_status = "active"
        self.device_trials = {}  # hwid -> expires_at
        self.logins = {}  # login_id -> {"status", "hwid", "transfer"}
        self.tokens = {}  # access token -> {"scope", "hwid", "link_n"}
        # scope -> (remarks, protocol) -> {"group", "ok": [(at, ticket)], "fail": [(at, ticket)]}
        self.net_map = {}
        self.notifications = [
            {"id": 1, "title": "Добро пожаловать", "text": "Это тестовое уведомление заглушки.", "read": False}
        ]

    def issue_tokens(self, scope, hwid, link_n=None):
        access = "acc_" + secrets.token_urlsafe(16)
        refresh = "ref_" + secrets.token_urlsafe(16)
        self.tokens[access] = {"scope": scope, "hwid": hwid, "link_n": link_n}
        return {
            "access_token": access,
            "access_expires_in": 900,
            "refresh_token": refresh,
            "refresh_expires_in": 7776000,
            "scope": scope,
        }

    def signed_config(self, hwid, scope, link_n=None, status=None):
        issued = now()
        return envelope(
            {
                "hwid": hwid,
                "scope": scope,
                "link_n": link_n,
                "issued_at": iso(issued),
                "expires_at": iso(issued + timedelta(days=7)),
                "sub_status": status or self.sub_status,
                "xray": sample_xray(4, ru_nodes=1),
            }
        )


STATE = State()


def endpoints_payload():
    return {
        "api": ["https://api.freedoomnetwork.org", "https://api-test.freedoomnetwork.org"],
        "subscription": [SUB_PREFIX],
        "site": ["https://freedoomvpn.org"],
        "issued_at": iso(now()),
    }


class Handler(BaseHTTPRequestHandler):
    server_version = "FreedoomMock/1"

    def log_message(self, fmt, *args):  # quiet by default
        if self.server.verbose:
            super().log_message(fmt, *args)

    # ---- helpers
    def _json(self, status, body):
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _error(self, status, code, message):
        self._json(status, {"ok": False, "error": {"code": code, "message": message}})

    def _body(self):
        length = int(self.headers.get("Content-Length") or 0)
        if not length:
            return {}
        try:
            value = json.loads(self.rfile.read(length))
            return value if isinstance(value, dict) else {}
        except ValueError:
            return {}

    def _token(self):
        header = self.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            return None
        return STATE.tokens.get(header[7:])

    def _hwid(self, body):
        return body.get("hwid") or self.headers.get("X-HWID") or ""

    # ---- routing
    def do_GET(self):
        self._dispatch("GET")

    def do_POST(self):
        self._dispatch("POST")

    def _dispatch(self, method):
        url = urlsplit(self.path)
        query = {k: v[-1] for k, v in parse_qs(url.query).items()}
        path = url.path
        if path == "/speedtest/204":
            self.send_response(204)
            self.end_headers()
            return
        if path == "/speedtest/file":
            size = max(0, min(int(query.get("size", "65536")), 512 * 1024))
            data = secrets.token_bytes(size)
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(size))
            self.end_headers()
            self.wfile.write(data)
            return
        body = self._body() if method == "POST" else {}
        if path.startswith("/mock/"):
            return self._mock(path, body)
        if not path.startswith(PREFIX):
            return self._error(404, "not_found", "not found")
        route = (method, path[len(PREFIX):])
        handler = ROUTES.get(route)
        if handler is None:
            return self._error(404, "not_found", "not found")
        with STATE.lock:
            handler(self, body, query)

    def _mock(self, path, body):
        with STATE.lock:
            if path == "/mock/telegram/confirm":
                login = STATE.logins.get(body.get("login_id"))
                if not login:
                    return self._error(404, "not_found", "login")
                login["status"] = "confirmed"
                login["transfer"] = {"result": body.get("result", "extended"), "days": body.get("days", 4)}
                return self._json(200, {"ok": True})
            if path == "/mock/telegram/deny":
                login = STATE.logins.get(body.get("login_id"))
                if login:
                    login["status"] = "denied"
                return self._json(200, {"ok": True})
            if path == "/mock/state":
                for key in ("sub_status", "trial_days", "payments_enabled"):
                    if key in body:
                        setattr(STATE, key, body[key])
                return self._json(200, {"ok": True})
        return self._error(404, "not_found", "not found")


# ---- API handlers (called with STATE.lock held)
TRANSFER_TEXTS = {
    "extended": "Пробный период продлён на {days} дн.",
    "used": "Пробный период на этом аккаунте уже использован. Оплатите подписку, а пока VPN на этом устройстве будет работать ещё сутки.",
    "one_device": "Пробный период предоставляется только для одного устройства. Чтобы пользоваться этим устройством, оплатите подписку.",
    "none": "",
}


# Node check settings (plan п. 7.2), signed like api_endpoints.
PROBE = {
    "ping_urls": ["https://api.freedoomnetwork.org/speedtest/204", "https://cp.cloudflare.com/"],
    "download_urls": [
        "https://api.freedoomnetwork.org/speedtest/file?size={bytes}",
        "https://speed.cloudflare.com/__down?bytes={bytes}",
    ],
    "download_bytes": 262144,
    "stall_ms": 2500,
    "top_n": 2,
}


def app_config(h, body, query):
    h._json(
        200,
        {
            "payments_enabled": STATE.payments_enabled,
            "whitelist_enabled": False,
            "trial_days": STATE.trial_days,
            "min_version": "0.0.0",
            "bot_username": "freedoomvpn_test_bot",
            "api_endpoints": envelope(endpoints_payload()),
            "probe": envelope(PROBE),
            # Automatic mode choice (owner decision of 17.12.2026): the
            # country by IP and the thresholds, signed together. The mock
            # country comes from MOCK_COUNTRY ("RU" by default, "" = null).
            "mode": envelope(mode_payload()),
            # Map of working servers: the daily anonymous pass and the
            # thresholds (main chat, 27.12.2026).
            "report_ticket": make_ticket(now()),
            "net_map": envelope(NET_MAP),
            "speedtest": {"url_204": "/speedtest/204", "url_file": "/speedtest/file"},
        },
    )


def app_trial(h, body, query):
    hwid = h._hwid(body)
    if not hwid:
        return h._error(400, "hwid_required", "HWID не передан")
    expires = STATE.device_trials.get(hwid)
    if expires is None:
        expires = now() + timedelta(days=STATE.trial_days)
        STATE.device_trials[hwid] = expires
    if expires <= now():
        return h._error(409, "trial_device_used", "Пробный период на этом устройстве закончился")
    h._json(
        200,
        {
            "config": STATE.signed_config(hwid, "device"),
            "trial_expires_at": iso(expires),
            "tokens": STATE.issue_tokens("device", hwid),
        },
    )


def telegram_start(h, body, query):
    login_id = "lg_" + secrets.token_urlsafe(8)
    STATE.logins[login_id] = {"status": "pending", "hwid": h._hwid(body), "transfer": None}
    h._json(
        200,
        {"login_id": login_id, "deep_link": f"https://t.me/freedoomvpn_test_bot?start=login_{login_id}", "expires_in": 600},
    )


def telegram_status(h, body, query):
    login = STATE.logins.get(query.get("login_id"))
    if login is None:
        return h._json(200, {"status": "expired"})
    if login["status"] != "confirmed":
        return h._json(200, {"status": login["status"]})
    transfer = login["transfer"] or {"result": "none", "days": 0}
    days = int(transfer.get("days") or 0)
    result = transfer.get("result", "none")
    if result in ("used", "one_device") and login["hwid"] in STATE.device_trials:
        cap = now() + timedelta(hours=24)
        STATE.device_trials[login["hwid"]] = min(STATE.device_trials[login["hwid"]], cap)
    h._json(
        200,
        {
            "status": "confirmed",
            "tokens": STATE.issue_tokens("account", login["hwid"]),
            "trial_transfer": {
                "result": result,
                "days_added": days if result == "extended" else 0,
                "text": TRANSFER_TEXTS.get(result, "").format(days=days),
            },
        },
    )


def access_code(h, body, query):
    if str(body.get("code", "")).strip().upper() != ACCESS_CODE:
        return h._error(400, "code_bad", "Код не найден или устарел")
    h._json(200, STATE.issue_tokens("link", h._hwid(body), link_n=2))


def app_link(h, body, query):
    url = str(body.get("url", ""))
    if not url.startswith(SUB_PREFIX) or len(url) <= len(SUB_PREFIX):
        return h._error(400, "link_foreign", "Приложение работает только с подпиской FreedoomVPN")
    hwid = h._hwid(body)
    h._json(200, {"config": STATE.signed_config(hwid, "link", link_n=1), "tokens": STATE.issue_tokens("link", hwid, link_n=1)})


def email_request(h, body, query):
    if "@" not in str(body.get("email", "")):
        return h._error(400, "email_bad", "Неверный email")
    if str(body["email"]).startswith("unbound"):
        return h._error(400, "email_not_linked", "Этот email не привязан. Зарегистрируйтесь через Telegram")
    h._json(200, {"ok": True})


def email_verify(h, body, query):
    if str(body.get("code", "")) != EMAIL_CODE:
        return h._error(400, "code_bad", "Неверный код")
    h._json(200, STATE.issue_tokens("account", h._hwid(body)))


def subscription(h, body, query):
    token = h._token()
    if token is None:
        return h._error(401, "unauthorized", "Нужен вход")
    links = [{"n": 1, "url": SUB_PREFIX + "mockShort1", "label": None, "devices_limit": 6}]
    if token["scope"] == "account":
        links += [
            {"n": 2, "url": SUB_PREFIX + "mockShort2", "label": "Мама", "devices_limit": 6},
            {"n": 3, "url": SUB_PREFIX + "mockShort3", "label": None, "devices_limit": 6},
        ]
    expires = now() + timedelta(days=30)
    h._json(
        200,
        {
            "status": STATE.sub_status,
            "tariff": "family",
            "tariff_name": "Семейный",
            "expires_at": iso(expires),
            "trial": False,
            "days_left": 30,
            "links": links,
        },
    )


def subscription_config(h, body, query):
    token = h._token()
    if token is None:
        return h._error(401, "unauthorized", "Нужен вход")
    link_n = token["link_n"] or int(query.get("link", "1"))
    h._json(200, {"config": STATE.signed_config(token["hwid"] or h._hwid(body), token["scope"], link_n=link_n)})


def auth_refresh(h, body, query):
    refresh = str(body.get("refresh_token", ""))
    if not refresh.startswith("ref_"):
        return h._error(401, "refresh_bad", "Нужен вход")
    h._json(200, STATE.issue_tokens("account", h._hwid(body)))


def auth_logout(h, body, query):
    token = h._token()
    if token is not None:
        header = h.headers.get("Authorization", "")[7:]
        STATE.tokens.pop(header, None)
    h._json(200, {"ok": True})


def heartbeat(h, body, query):
    h._json(200, {"ok": True})


def notifications(h, body, query):
    h._json(200, {"notifications": STATE.notifications})


def notifications_read(h, body, query):
    ids = set(body.get("ids") or [])
    for item in STATE.notifications:
        if item["id"] in ids:
            item["read"] = True
    h._json(200, {"ok": True})


# Anonymous: the App sends these without X-HWID / X-Install-Id (plan п. 7.4).
REPORT_FIELDS = {
    "node", "group", "connection", "at", "operator_code", "operator_name", "protocol", "delay_ms", "kbps", "cut_off", "limited",
    # Map of working servers (27.12.2026).
    "net", "mcc_mnc", "zone", "ttfb_ms", "status",
}
STATUSES = {"ok", "limited", "na"}


def probe_report(h, body, query):
    reports = body.get("reports")
    if not isinstance(reports, list) or len(reports) > 100:
        return h._error(400, "bad_reports", "reports")
    if h.headers.get("X-HWID") or h.headers.get("X-Install-Id") or h.headers.get("Authorization"):
        return h._error(400, "not_anonymous", "probe reports must not identify the device")
    ticket = h.headers.get("X-Report-Ticket")
    moment = now()
    if not ticket_ok(ticket, moment):
        return h._error(401, "bad_ticket", "a daily report_ticket from /app/config is required")
    for item in reports:
        if not isinstance(item, dict) or not {"node", "connection", "at"} <= set(item) or set(item) - REPORT_FIELDS:
            return h._error(400, "bad_reports", "record fields")
        if "status" in item and item["status"] not in STATUSES:
            return h._error(400, "bad_reports", "status")
    for item in reports:
        scope = scope_of(item.get("net"), item.get("mcc_mnc"), item.get("zone"))
        status = item.get("status")
        if scope is None or status is None:
            continue
        key = (item["node"], item.get("protocol"))
        entry = STATE.net_map.setdefault(scope, {}).setdefault(key, {"group": item.get("group", "foreign"), "ok": [], "fail": []})
        (entry["ok"] if status == "ok" else entry["fail"]).append((moment, ticket))
    h._json(200, {"ok": True, "accepted": len(reports)})


def node_state(entry, moment):
    """ok: a success within ok_minutes; limited / blocked: failures of
    min_devices devices within fail_minutes and no success after them;
    older than stale_minutes: unknown."""
    oks = [at for at, _ in entry["ok"]]
    fails = entry["fail"]
    last_ok = max(oks) if oks else None
    last_any = max([*oks, *[at for at, _ in fails]], default=None)
    if last_any is None or moment - last_any > timedelta(minutes=NET_MAP["stale_minutes"]):
        return "unknown", last_ok
    if last_ok and moment - last_ok <= timedelta(minutes=NET_MAP["ok_minutes"]):
        return "ok", last_ok
    recent = [(at, t) for at, t in fails if moment - at <= timedelta(minutes=NET_MAP["fail_minutes"]) and (last_ok is None or at > last_ok)]
    if len({t for _, t in recent}) >= NET_MAP["min_devices"]:
        return ("blocked" if len(recent) >= 3 else "limited"), last_ok
    return "unknown", last_ok


def net_map(h, body, query):
    if not ticket_ok(h.headers.get("X-Report-Ticket"), now()):
        return h._error(401, "bad_ticket", "a daily report_ticket from /app/config is required")
    scope = scope_of(query.get("net"), query.get("mcc_mnc"), query.get("zone"))
    if scope is None:
        return h._error(400, "bad_scope", "net=mobile&mcc_mnc=…[&zone=…] or net=wifi")
    moment = now()
    nodes = []
    for (remarks, protocol), entry in sorted(STATE.net_map.get(scope, {}).items(), key=lambda kv: kv[0][0]):
        state, last_ok = node_state(entry, moment)
        devices = len({t for _, t in entry["ok"] + entry["fail"]})
        nodes.append({
            "remarks": remarks, "group": entry["group"], "protocol": protocol, "state": state,
            "last_ok_at": iso(last_ok) if last_ok else None, "devices": devices,
        })
    rank = {}
    for node in nodes:
        if node["protocol"]:
            score = rank.setdefault(node["protocol"], 0)
            rank[node["protocol"]] = score + (1 if node["state"] == "ok" else -1 if node["state"] in ("limited", "blocked") else 0)
    order = [p for p, _ in sorted(rank.items(), key=lambda kv: -kv[1])]
    h._json(200, envelope({
        "scope": scope, "generated_at": iso(moment), "ttl_s": 300, "nodes": nodes, "protocol_order": order,
    }))


def app_version(h, body, query):
    h._json(
        200,
        {"version": "0.0.0", "min_version": "0.0.0", "url": None, "fallback_url": None, "sha256": None, "changelog_ru": "", "changelog_en": ""},
    )


ROUTES = {
    ("GET", "/app/config"): app_config,
    ("POST", "/app/trial"): app_trial,
    ("POST", "/app/link"): app_link,
    ("GET", "/app/subscription-config"): subscription_config,
    ("POST", "/app/heartbeat"): heartbeat,
    ("POST", "/app/probe-report"): probe_report,
    ("GET", "/app/net-map"): net_map,
    ("GET", "/app/version"): app_version,
    ("POST", "/auth/telegram/start"): telegram_start,
    ("GET", "/auth/telegram/status"): telegram_status,
    ("POST", "/auth/access-code"): access_code,
    ("POST", "/auth/email/request"): email_request,
    ("POST", "/auth/email/verify"): email_verify,
    ("POST", "/auth/refresh"): auth_refresh,
    ("POST", "/auth/logout"): auth_logout,
    ("GET", "/subscription"): subscription,
    ("GET", "/notifications"): notifications,
    ("POST", "/notifications/read"): notifications_read,
}


def make_server(host="127.0.0.1", port=8080, verbose=False):
    server = ThreadingHTTPServer((host, port), Handler)
    server.verbose = verbose
    return server


def main():
    parser = argparse.ArgumentParser(description="FreedoomVPN mock API")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8080)
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args()
    server = make_server(args.host, args.port, args.verbose)
    print(f"FreedoomVPN mock API on http://{args.host}:{args.port}{PREFIX}")
    server.serve_forever()


if __name__ == "__main__":
    main()
