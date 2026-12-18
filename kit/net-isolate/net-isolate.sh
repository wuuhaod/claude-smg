#!/bin/sh
# 以 root 在 sbx 沙箱内执行：封禁非代理出站（本地 DNS、UDP、IPv6）。
# 目标：仅保留经 gateway.docker.internal 到网关容器的代理通路；规则写入是幂等的。
set -eu

# 必须在封 DNS 前解析 gateway.docker.internal，结果会固定写入 /etc/hosts。
ip=$(getent ahostsv4 gateway.docker.internal 2>/dev/null | awk 'NR==1{print $1}' || true)
if [ -z "$ip" ]; then
  ip=$(ip -4 route 2>/dev/null | awk '/^default/{print $3; exit}' || true)
fi
if [ -z "$ip" ]; then
  echo "net-isolate: cannot determine gateway.docker.internal IPv4 address" >&2
  exit 1
fi

# 用解析出的 IPv4 覆盖 /etc/hosts 中 gateway.docker.internal，保证封 DNS 后代理入口仍可解析。
filtered=$(grep -v 'gateway\.docker\.internal' /etc/hosts 2>/dev/null || true)
{
  if [ -n "$filtered" ]; then printf '%s\n' "$filtered"; fi
  printf '%s\tgateway.docker.internal\n' "$ip"
} > /etc/hosts

# 封禁非 loopback 的所有 UDP（DNS/53、QUIC 等），并单独封禁 TCP DNS。
iptables -C OUTPUT ! -o lo -p udp -j REJECT 2>/dev/null || \
  iptables -I OUTPUT 1 ! -o lo -p udp -j REJECT
iptables -C OUTPUT -p tcp --dport 53 -j REJECT 2>/dev/null || \
  iptables -I OUTPUT 2 -p tcp --dport 53 -j REJECT

# IPv6 仅允许 loopback，其余出站全部丢弃。
ip6tables -C OUTPUT -o lo -j ACCEPT 2>/dev/null || \
  ip6tables -I OUTPUT 1 -o lo -j ACCEPT
ip6tables -P OUTPUT DROP
