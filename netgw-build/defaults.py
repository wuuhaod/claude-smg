#!/usr/bin/env python3
"""Apply runtime defaults after mihomo starts.

等待 mihomo REST API 就绪后：
1. 把 GLOBAL 组的当前选择切到节点选择组（可用 GW_GLOBAL_GROUP 或 selector_group 覆盖）；
2. 如果设置了 GW_DEFAULT_NODE，则在选定组内切换到指定节点。
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


# 发送带 Bearer secret 的 API 请求，返回响应文本。
def _req(method, path, body=None):
    url = f"http://127.0.0.1:{os.environ.get('GW_CTL_PORT', '9091')}{path}"
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    secret = os.environ.get("GW_SECRET", "")
    if secret:
        req.add_header("Authorization", f"Bearer {secret}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=5) as resp:
        return resp.read().decode("utf-8", "replace")


# 轮询 /version，等待 mihomo API 启动（最多 timeout 秒）。
def wait_ready(timeout=30.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            _req("GET", "/version")
            return True
        except Exception:
            time.sleep(0.3)
    return False


# 读取 JSON API，短暂重试以覆盖启动竞态。
def get_json(path, timeout=20.0):
    deadline = time.time() + timeout
    while True:
        try:
            return json.loads(_req("GET", path))
        except Exception:
            if time.time() >= deadline:
                raise
            time.sleep(0.3)


SELECTOR_FILE = "/root/.config/mihomo/selector_group"


# 候选优先级：GW_GLOBAL_GROUP 环境变量 > selector_group 文件；只返回 GLOBAL 中存在的组名。
def choose_group(all_names):
    candidates = []
    env = os.environ.get("GW_GLOBAL_GROUP", "").strip()
    if env:
        candidates.append(env)
    try:
        with open(SELECTOR_FILE, encoding="utf-8") as fh:
            file_val = fh.read().strip()
            if file_val:
                candidates.append(file_val)
    except Exception:
        pass
    for cand in candidates:
        if cand in all_names:
            return cand
    return None


def main():
    # 等待 API 后读取 GLOBAL 组可选值，并设置默认选择组。
    if not wait_ready():
        print("netgw defaults: API not ready", file=sys.stderr)
        return 1
    try:
        proxies = get_json("/proxies/GLOBAL")
        group = choose_group(proxies.get("all") or [])
        if not group:
            print("netgw defaults: no selector group found for GLOBAL", file=sys.stderr)
            return 1
        if proxies.get("now") != group:
            _req("PUT", "/proxies/GLOBAL", {"name": group})
        print(f"netgw defaults: GLOBAL -> {group}")
    except Exception as exc:
        print(f"netgw defaults: set GLOBAL failed: {exc}", file=sys.stderr)
        return 1
    # 可选：把默认节点组切换到 GW_DEFAULT_NODE 指定的节点（不存在时仅告警）。
    node = os.environ.get("GW_DEFAULT_NODE", "").strip()
    if node:
        try:
            path = "/proxies/" + urllib.parse.quote(group, safe="")
            data = get_json(path)
            if node in (data.get("all") or []):
                _req("PUT", path, {"name": node})
                print(f"netgw defaults: {group} -> {node}")
            else:
                print(f"netgw defaults: node not in {group}: {node}", file=sys.stderr)
        except Exception as exc:
            print(f"netgw defaults: set node failed: {exc}", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
