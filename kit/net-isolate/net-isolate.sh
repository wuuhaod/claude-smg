#!/bin/sh
# Run as root inside an sbx sandbox.
# Locks all non-proxy egress: no local DNS, no UDP, no IPv6.
set -eu

# Resolve the sbx proxy gateway before DNS is blocked.
ip=$(getent ahostsv4 gateway.docker.internal 2>/dev/null | awk 'NR==1{print $1}' || true)
if [ -z "$ip" ]; then
  ip=$(ip -4 route 2>/dev/null | awk '/^default/{print $3; exit}' || true)
fi
if [ -z "$ip" ]; then
  echo "net-isolate: cannot determine gateway.docker.internal IPv4 address" >&2
  exit 1
fi

# Keep gateway.docker.internal resolvable without DNS.
filtered=$(grep -v 'gateway\.docker\.internal' /etc/hosts 2>/dev/null || true)
{
  if [ -n "$filtered" ]; then printf '%s\n' "$filtered"; fi
  printf '%s\tgateway.docker.internal\n' "$ip"
} > /etc/hosts

# Block all non-loopback UDP (DNS, QUIC, etc.) and DNS over TCP.
iptables -C OUTPUT ! -o lo -p udp -j REJECT 2>/dev/null || \
  iptables -I OUTPUT 1 ! -o lo -p udp -j REJECT
iptables -C OUTPUT -p tcp --dport 53 -j REJECT 2>/dev/null || \
  iptables -I OUTPUT 2 -p tcp --dport 53 -j REJECT

# Block all IPv6 egress except loopback.
ip6tables -C OUTPUT -o lo -j ACCEPT 2>/dev/null || \
  ip6tables -I OUTPUT 1 -o lo -j ACCEPT
ip6tables -P OUTPUT DROP
