#!/usr/bin/env python3
"""Generate the container mihomo gateway config from SUB_URL.

流程：
1. 下载订阅 YAML（SUB_URL 必须配置）。
2. 强制写入监听端口和控制端口；模式仅允许 rule/global；规则统一收敛为 MATCH,<selector>。
3. 选择节点选择组（GW_GLOBAL_GROUP > 常见组名 > 第一个 select 组 > 第一个组 > 合成）。
4. 关闭 TUN 和 geo 自动更新（网关只做前向代理，不在容器内做流量劫持）。
5. 生成 nginx 配置：/proxies 与 /configs 走 guard 拦截 DIRECT，其余请求透传到 mihomo API。
6. 生成 MetaCubeXD 的 config.js，预填本机 API 地址和 secret，实现打开即自动连接。
7. 以 0600 权限原子替换 config.yaml，并把默认节点组写入 selector_group。
"""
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
    """按优先级选择默认节点组；必要时从 proxies 合成一个选择组。"""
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

    # 下载订阅并解析为 YAML mapping。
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

    # 读取网关端口、鉴权密钥和默认模式配置。
    secret = os.environ.get("GW_SECRET", "").strip()
    mixed_port = int(os.environ.get("GW_MIXED_PORT", "7890"))
    ctl_port = int(os.environ.get("GW_CTL_PORT", "9091"))
    edge_port = int(os.environ.get("GW_EDGE_PORT", "9090"))
    guard_port = int(os.environ.get("GW_GUARD_PORT", "9092"))

    # 强制覆盖会影响容器网关行为的字段，避免订阅自带配置破坏约定。
    cfg["mixed-port"] = mixed_port
    cfg["allow-lan"] = True
    cfg["bind-address"] = "*"
    mode = os.environ.get("GW_MODE", "").strip()
    if mode in ("rule", "global"):
        cfg["mode"] = mode
    elif cfg.get("mode") not in ("rule", "global"):
        cfg["mode"] = "rule"
    # 规则统一强制走 selector，禁止订阅携带 DIRECT / 规则分流。
    selector = pick_selector(cfg)
    if not selector:
        print("netgw init: no proxy group or proxies found", file=sys.stderr)
        return 1
    cfg["rules"] = [f"MATCH,{selector}"]
    cfg["external-controller"] = f"127.0.0.1:{ctl_port}"
    if secret:
        cfg["secret"] = secret
    cfg["external-ui"] = os.path.join(CONFIG_DIR, "ui")

    # 容器网关不需要 TUN：sbx daemon 已把出站流量作为前向代理发到 7890。
    tun = cfg.get("tun")
    if not isinstance(tun, dict):
        tun = {}
    tun["enable"] = False
    cfg["tun"] = tun
    cfg["geo-auto-update"] = False

    os.makedirs(CONFIG_DIR, exist_ok=True)

    # nginx 位于 guard 前：仅 /proxies 和 /configs 走 guard，其余 API/UI 直通 mihomo。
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

    # MetaCubeXD 首次打开自动连接本机 API（地址和 secret 预写入 localStorage）。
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

    # 原子写入配置文件，避免 mihomo 读到半截 YAML。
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

    # 输出摘要，便于 docker logs / docker compose logs 排查初始化结果。
    nodes = len(cfg.get("proxies") or [])
    groups = [g.get("name") for g in (cfg.get("proxy-groups") or []) if isinstance(g, dict)]
    print(
        f"netgw init: nodes={nodes} groups={groups} selector={selector} mode={cfg.get('mode')} "
        f"mixed-port={mixed_port} controller=127.0.0.1:{ctl_port} edge=0.0.0.0:{edge_port} tun=disabled"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
