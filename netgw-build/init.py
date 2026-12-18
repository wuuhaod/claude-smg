#!/usr/bin/env python3
"""Fetch the Clash/mihomo subscription and write a container-gateway config."""
import json
import os
import sys
import tempfile
import urllib.request

import yaml

CONFIG_DIR = "/root/.config/mihomo"
CONFIG_PATH = os.path.join(CONFIG_DIR, "config.yaml")
SELECTOR_FILE = os.path.join(CONFIG_DIR, "selector_group")


def pick_selector(cfg):
    groups = [g for g in (cfg.get("proxy-groups") or []) if isinstance(g, dict) and g.get("name")]
    names = [g["name"] for g in groups]
    override = os.environ.get("GW_GLOBAL_GROUP", "").strip()
    if override and override in names:
        return override
    for cand in ("节点选择", "PROXY", "Proxy", "代理"):
        if cand in names:
            return cand
    for g in groups:
        if g.get("type") == "select":
            return g["name"]
    if names:
        return names[0]
    proxies = [p.get("name") for p in (cfg.get("proxies") or []) if isinstance(p, dict) and p.get("name")]
    if proxies:
        name = "节点选择"
        cfg["proxy-groups"] = [{"name": name, "type": "select", "proxies": proxies}]
        return name
    return None


def main() -> int:
    sub_url = os.environ.get("SUB_URL", "").strip()
    if not sub_url:
        print("netgw init: SUB_URL is required", file=sys.stderr)
        return 1

    req = urllib.request.Request(sub_url, headers={"User-Agent": "mihomo/netgw"})
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read().decode("utf-8")
    except Exception as exc:
        print(f"netgw init: download failed: {exc}", file=sys.stderr)
        return 1

    try:
        cfg = yaml.safe_load(raw)
    except Exception as exc:
        print(f"netgw init: invalid yaml: {exc}", file=sys.stderr)
        return 1
    if not isinstance(cfg, dict):
        print("netgw init: subscription is not a yaml mapping", file=sys.stderr)
        return 1

    secret = os.environ.get("GW_SECRET", "").strip()
    mixed_port = int(os.environ.get("GW_MIXED_PORT", "7890"))
    ctl_port = int(os.environ.get("GW_CTL_PORT", "9091"))
    edge_port = int(os.environ.get("GW_EDGE_PORT", "9090"))
    guard_port = int(os.environ.get("GW_GUARD_PORT", "9092"))

    cfg["mixed-port"] = mixed_port
    cfg["allow-lan"] = True
    cfg["bind-address"] = "*"
    mode = os.environ.get("GW_MODE", "").strip()
    if mode in ("rule", "global"):
        cfg["mode"] = mode
    elif cfg.get("mode") not in ("rule", "global"):
        cfg["mode"] = "rule"
    selector = pick_selector(cfg)
    if not selector:
        print("netgw init: no proxy group or proxies found", file=sys.stderr)
        return 1
    cfg["rules"] = [f"MATCH,{selector}"]
    cfg["external-controller"] = f"127.0.0.1:{ctl_port}"
    if secret:
        cfg["secret"] = secret
    cfg["external-ui"] = os.path.join(CONFIG_DIR, "ui")

    tun = cfg.get("tun")
    if not isinstance(tun, dict):
        tun = {}
    tun["enable"] = False
    cfg["tun"] = tun
    cfg["geo-auto-update"] = False

    os.makedirs(CONFIG_DIR, exist_ok=True)

    nginx_dir = "/etc/nginx/http.d"
    if os.path.isdir(nginx_dir):
        nginx_conf = (
            "server {\n"
            f"    listen 0.0.0.0:{edge_port};\n"
            "    access_log off;\n"
            "    location ^~ /proxies {\n"
            f"        proxy_pass http://127.0.0.1:{guard_port};\n"
            "        proxy_http_version 1.1;\n"
            "        proxy_set_header Host $host;\n"
            "    }\n"
            "    location = /configs {\n"
            f"        proxy_pass http://127.0.0.1:{guard_port};\n"
            "        proxy_http_version 1.1;\n"
            "        proxy_set_header Host $host;\n"
            "    }\n"
            "    location / {\n"
            f"        proxy_pass http://127.0.0.1:{ctl_port};\n"
            "        proxy_http_version 1.1;\n"
            "        proxy_set_header Upgrade $http_upgrade;\n"
            "        proxy_set_header Connection \"upgrade\";\n"
            "        proxy_set_header Host $host;\n"
            "        proxy_buffering off;\n"
            "    }\n"
            "}\n"
        )
        with open(os.path.join(nginx_dir, "default.conf"), "w") as fh:
            fh.write(nginx_conf)

    ui_dir = cfg["external-ui"]
    public_api_url = os.environ.get("GW_PUBLIC_API_URL") or (
        f"http://127.0.0.1:{os.environ.get('GW_UI_PORT', '19090')}"
    )
    if os.path.isdir(ui_dir):
        config_js = (
            "window.__METACUBEXD_CONFIG__ = {\n"
            f"  defaultBackendURL: {json.dumps(public_api_url)},\n"
            "  githubToken: '',\n"
            "};\n"
            "(function () {\n"
            "  try {\n"
            f"    var entry = {{id: 'netgw', url: {json.dumps(public_api_url)}, secret: {json.dumps(secret)}}};\n"
            "    localStorage.setItem('endpointList', JSON.stringify([entry]));\n"
            "    localStorage.setItem('selectedEndpoint', 'netgw');\n"
            "  } catch (e) {}\n"
            "})();\n"
        )
        with open(os.path.join(ui_dir, "config.js"), "w") as fh:
            fh.write(config_js)

    fd, tmp = tempfile.mkstemp(dir=CONFIG_DIR, prefix=".config.", suffix=".yaml")
    try:
        with os.fdopen(fd, "w") as fh:
            yaml.safe_dump(cfg, fh, allow_unicode=True, sort_keys=False)
        os.chmod(tmp, 0o600)
        os.replace(tmp, CONFIG_PATH)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    with open(SELECTOR_FILE, "w") as fh:
        fh.write(selector + "\n")

    nodes = len(cfg.get("proxies") or [])
    groups = [g.get("name") for g in (cfg.get("proxy-groups") or []) if isinstance(g, dict)]
    print(
        f"netgw init: nodes={nodes} groups={groups} selector={selector} mode={cfg.get('mode')} "
        f"mixed-port={mixed_port} controller=127.0.0.1:{ctl_port} edge=0.0.0.0:{edge_port} tun=disabled"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
