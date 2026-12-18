# 基础镜像自带上游 mihomo 内核。
FROM metacubex/mihomo:v1.19.35

# 安装容器内 CLI 所需工具，并下载 MetaCubeXD 静态控制台。
RUN apk add --no-cache curl jq python3 py3-yaml nginx \
 && mkdir -p /root/.config/mihomo/ui \
 && curl -fsSL --retry 3 -o /tmp/metacubexd.tgz https://github.com/MetaCubeX/metacubexd/releases/download/v1.280.2/compressed-dist.tgz \
 && tar xzf /tmp/metacubexd.tgz -C /root/.config/mihomo/ui \
 && rm -f /tmp/metacubexd.tgz

# 注入配置生成、启动、guard、默认设置和容器内 CLI 脚本。
COPY init.py /usr/local/bin/netgw_init.py
COPY defaults.py /usr/local/bin/netgw_defaults.py
COPY guard.py /usr/local/bin/netgw_guard.py
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY netgw /usr/local/bin/netgw

RUN chmod +x /usr/local/bin/netgw_init.py /usr/local/bin/netgw_defaults.py /usr/local/bin/netgw_guard.py /usr/local/bin/entrypoint.sh /usr/local/bin/netgw

# 入口脚本负责生成配置并启动 mihomo / nginx / guard。
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
