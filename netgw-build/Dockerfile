FROM metacubex/mihomo:v1.19.35

RUN apk add --no-cache curl jq python3 py3-yaml nginx \
 && mkdir -p /root/.config/mihomo/ui \
 && curl -fsSL --retry 3 -o /tmp/metacubexd.tgz https://github.com/MetaCubeX/metacubexd/releases/download/v1.280.2/compressed-dist.tgz \
 && tar xzf /tmp/metacubexd.tgz -C /root/.config/mihomo/ui \
 && rm -f /tmp/metacubexd.tgz

COPY init.py /usr/local/bin/netgw_init.py
COPY defaults.py /usr/local/bin/netgw_defaults.py
COPY guard.py /usr/local/bin/netgw_guard.py
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY netgw /usr/local/bin/netgw

RUN chmod +x /usr/local/bin/netgw_init.py /usr/local/bin/netgw_defaults.py /usr/local/bin/netgw_guard.py /usr/local/bin/entrypoint.sh /usr/local/bin/netgw

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
