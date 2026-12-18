#!/bin/sh
# 容器入口（PID 1）：
#   1. 生成 mihomo 配置；
#   2. 依次启动 mihomo、nginx、API guard 和默认设置任务；
#   3. 捕获 TERM/INT 并转发给常驻子进程，等待 mihomo 退出。
set -eu
# 生成 config.yaml（失败则容器直接退出，set -e 生效）。
python3 /usr/local/bin/netgw_init.py
mkdir -p /run/nginx
# mihomo：代理内核，监听 7890（代理）与 9091（控制 API）。
/mihomo -f /root/.config/mihomo/config.yaml &
pid=$!
# nginx：对外提供 UI 和受 guard 保护的 API。
nginx -g 'daemon off;' &
npid=$!
# guard：阻止通过 API 选择 DIRECT 或切换 direct 模式。
python3 /usr/local/bin/netgw_guard.py &
gpid=$!
# 默认设置任务：等 API 就绪后设置 GLOBAL/默认节点；失败不影响容器启动。
python3 /usr/local/bin/netgw_defaults.py || true &
# 收到停止信号时转发给三个常驻子进程。
trap 'kill -TERM "$pid" "$npid" "$gpid" 2>/dev/null || true' TERM INT
wait "$pid"
