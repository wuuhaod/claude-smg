# CLAUDE.md

本文件为 Claude Code 在本仓库工作时的入口速查。项目完整规则与不变量见 `AGENTS.md`，两者冲突时以 `AGENTS.md` 为准；面向用户的说明见 `README.md`。

## 项目一句话

单容器 mihomo 网络网关（`dev-netgw`）：前向代理 7890 + MetaCubeXD 面板 + nginx（9090→controller 9091/guard 9092），强制规则 `MATCH,<selector>`，任何组和运行模式都不能选 `DIRECT`/`direct`。

## 关键命令

```bash
cp .env.example .env        # 本地填写 SUB_URL / GW_SECRET
# 本地无远程 URL 时：SUB_URL=file:///run/netgw/local/subscription.yaml
# 并把 YAML 放进 local-config/（已只读挂载、git 忽略）
./gw up                     # 构建 + 启动
./gw status
./gw nodes / ./gw node <名字|序号>
./gw mode rule|global       # direct 被拒绝
./gw test <url>
./gw update
./gw logs
.\gw.ps1 up                # Windows PowerShell 等价命令
gw.cmd up                  # Windows CMD 等价命令
```

验证改动：`sh -n gw netgw-build/*.sh`、Python compile 检查、`docker compose config`，以及实际 `./gw up` 后验证 guard 返回码（DIRECT/direct → 403，其余 204/200）。未经用户明确要求不要 commit/push，不要提交 `.env` 或 `credentials.md`。

## 不可违反的约定

- 不启用 TUN / 不加 `NET_ADMIN`；controller 只监听容器内 `127.0.0.1:9091`，宿主端口只绑 `127.0.0.1`。
- 不绕过 guard：nginx 必须把 `/proxies*` 和 `/configs` 交给 guard；`guard.py` 必须拦截 `name: DIRECT` 和 `mode: direct`，但放行其他节点/组以及 `rule`/`global` 模式。
- 不硬编码 selector 组名 `节点选择`；用 `pick_selector()` / `/root/.config/mihomo/selector_group` 动态识别。
- 不在仓库中写入任何订阅 URL、节点凭据、`GW_SECRET`、本机绝对路径；配置只通过环境变量占位注入。
- 不修改 UI 的“仅绑定本容器自动登录”逻辑；不要恢复已删除的看门狗轮询。
- 固定版本：mihomo `v1.19.35`、MetaCubeXD `v1.280.2`；升级需实测并同步 README。
