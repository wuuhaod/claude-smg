# AGENTS.md — claude-smg

> 项目级规则。修改本仓库前先读本文件；面向人的完整说明见 `README.md`。
> 本文件描述必须保持的行为约定与验证方式，不重复 README 的全部用法。

---

## 一、这是什么

一个单容器网络网关：`metacubex/mihomo`（前向代理混合端口 7890 + 元数据控制接口）+ 内置 MetaCubeXD 网页面板 + nginx 边界 + Python guard。

核心目标：
- 让 sbx 或本地客户端的出站流量统一经过本容器的 mihomo，而不是宿主机代理客户端；
- 任何组（包括 `GLOBAL`）都不能选择 `DIRECT`，运行模式不能选 `direct`，订阅里的 `DIRECT/REJECT` 规则不生效；
- 容器镜像自包含、版本固定、配置从环境变量生成，不依赖宿主机脚本或持久化挂载。

## 二、不可破坏的不变量

1. **不再引入 TUN**：不添加 `/dev/net/tun`、`NET_ADMIN`、`tun.enable: true`；容器网关只需前向代理入口 `mixed-port: 7890`。
2. **端口与边界分离**：
   - mihomo controller 只监听容器内 `127.0.0.1:9091`；
   - guard 只监听容器内 `127.0.0.1:9092`；
   - nginx 监听容器 `0.0.0.0:9090`（宿主映射只到 `127.0.0.1:${GW_UI_PORT:-19090}`，默认 19090）；
   - 代理端口映射只到宿主 `127.0.0.1:${GW_PROXY_PORT:-17890}`，默认 17890；`gw` 可按占用自动选择端口并写入 `.gw-ports`；
   - 容器不接入其他 compose 网络（不要恢复 `dev-network`）。
3. **DIRECT 拦截三层同时存在，不可只依赖其中一层**：
   - `init.py`：`rules` 强制替换为仅 `MATCH,<selector>`；`mode` 只接受 `rule|global`；
   - `guard.py`：`PUT/PATCH /proxies/*` 的 `name` 为 `DIRECT` 返回 403；`PATCH/PUT /configs` 的 `mode` 为 `direct` 返回 403；其余放行；
   - `netgw` CLI：`mode direct` 和选择 `DIRECT` 必须拒绝；同时允许在 `GLOBAL` 选择非 DIRECT 项；
   - nginx 必须把 `/proxies*`、`/configs` 转给 guard，不能绕过 guard 直连 controller。
   - `./gw raw` 故意直达 `127.0.0.1:9091`，属于受信任运维逃逸口，不要把它当普通命令暴露给外部。
4. **selector 组不得硬编码**：订阅组名不一定叫 `节点选择`。`init.py` 的 `pick_selector()` 顺序为：`GW_GLOBAL_GROUP`（若存在）→ `节点选择` → `PROXY` → `Proxy` → `代理` → 第一个 `select` 组 → 第一个组 → 只有 `proxies` 时自动创建 `节点选择` 组。检测结果写入容器 `/root/.config/mihomo/selector_group`，`defaults.py` 和 `netgw` CLI 都从该文件/环境变量动态解析，必须排除 `GLOBAL`。
5. **凭据不入库**：`compose.yml` 只能用环境变量占位 `${SUB_URL}` / `${GW_SECRET}`；`.env`、`credentials.md`、`local-config/*`（除 `.gitkeep`）必须在 `.gitignore` 中；README/AGENTS/CLAUDE/代码/测试中不得出现真实订阅 URL、节点信息或 secret。不得把 `.env` 加入版本控制。本地配置目录 `local-config/` 只读挂载到容器 `/run/netgw/local`，支持 `SUB_URL=file:///run/netgw/local/subscription.yaml`，仍必须走 `init.py` 生成配置（强制规则/模式/端口），不要绕过。
6. **UI 只绑定本容器**：`init.py` 每次生成 `ui/config.js` 时写入 `localStorage.endpointList`（仅当前容器 endpoint）并选中 `netgw`，用于自动登录和锁定后端；不要改成多 endpoint 管理界面。该面板只是运行态控制台，不是配置文件/订阅管理器。
7. **默认模式与 GLOBAL**：`compose.yml` 默认 `GW_MODE=global`；`defaults.py` 在启动/重载后把 `GLOBAL` 设为 selector 组且只设置一次（不要恢复周期性看门狗，之前已确认会覆盖用户在 GLOBAL 的合法选择）。
8. **版本固定**：`Dockerfile` 固定 mihomo `v1.19.35` 和 MetaCubeXD `v1.280.2`；升级需同步验证并更新 README/验证说明。
9. **不擅自 git push**：未经用户明确要求，不配置 remote、不提交推送。改动请只落在工作区，并说明验证结果。

## 三、模块职责

| 文件 | 职责 |
|---|---|
| `compose.yml` | 服务 `netgw` / 容器 `dev-netgw` / 镜像 `dev-netgw:local`；端口 loopback 映射；环境变量注入 |
| `gw` | Linux/macOS 宿主 POSIX CLI 包装：读取 `.env`，支持 `DOCKER_CONTEXT` 覆盖，调用 `docker compose` / `docker exec` |
| `gw.ps1` | Windows PowerShell 等价包装，命令集合与 `gw` 一致；修改 `gw` 行为时需同步维护两者 |
| `gw.cmd` | Windows CMD 包装，调用 `gw.ps1`（`-ExecutionPolicy Bypass`）并传递退出码；三端脚本行为必须保持一致 |
| `uninstall` / `uninstall.ps1` / `uninstall.cmd` | 三端独立卸载入口：清理 compose/容器/镜像/.gw-ports，并恢复或取消 sbx `proxy.sandbox`；不依赖 `gw` 或 `.env` 存在；PowerShell 与 POSIX 均支持 `DOCKER_CONTEXT` |
| `netgw-build/Dockerfile` | 固定基础镜像；安装 nginx/curl/jq/python3/py3-yaml；下载固定版本 MetaCubeXD；拷入脚本 |
| `netgw-build/init.py` | 拉订阅 YAML；强制重写端口/模式/规则/UI/controller；生成 nginx 配置和 `ui/config.js`；写 `selector_group` |
| `netgw-build/defaults.py` | 等待 API 后把 `GLOBAL` 设为 selector 组；可选 `GW_DEFAULT_NODE` |
| `netgw-build/guard.py` | loopback HTTP guard：只检查 `/proxies*` 和 `/configs` 的写入请求 JSON，拦截 DIRECT / mode direct，其余透传 |
| `netgw-build/entrypoint.sh` | 运行 init → 启动 mihomo、nginx、guard、defaults；trap 转发 TERM/INT 并清理子进程 |
| `netgw-build/netgw` | 容器内 CLI：status/groups/nodes/node/mode/url/test/delay/update/reload/raw/help；默认 API `127.0.0.1:9091` |

## 四、常用命令与验证

```bash
# 语法与配置静态检查
sh -n gw netgw-build/entrypoint.sh netgw-build/netgw
python3 -c "compile(open('netgw-build/init.py').read(),'init.py','exec')"
python3 -c "compile(open('netgw-build/defaults.py').read(),'defaults.py','exec')"
python3 -c "compile(open('netgw-build/guard.py').read(),'guard.py','exec')"
# 用临时 env 校验 compose（不要在仓库里放真实 .env）
docker compose --env-file /tmp/test.env -f compose.yml config >/dev/null
```

改动后必须实际构建并验证（如本机缺少真实 `.env`，用测试环境或已有部署环境验证核心行为）：

```bash
./gw build && ./gw up && ./gw status
# 边界行为（用 .env 中的 GW_SECRET 作为 Bearer）：
#   GET  /version、/proxies、/rules       -> 200
#   PUT  /proxies/GLOBAL {"name":"DIRECT"} -> 403
#   PUT  /proxies/<任意组> {"name":"DIRECT"} -> 403
#   PATCH /configs {"mode":"direct"}       -> 403
#   PUT  /proxies/GLOBAL {"name":"<非DIRECT>"} -> 204
#   PATCH /configs {"mode":"rule"} / global -> 204
# CLI：./gw mode direct / ./gw node DIRECT 必须报错
```

## 五、注意点

- 修改 `init.py` 的 nginx 配置后要重启容器验证 `/ui`、`/proxies`、`/rules` 与 WebSocket 都能工作。
- 任何涉及路由规则、guard 判断、CLI 拒绝逻辑的改动都属于安全边界改动；改前先做第一性原理分析（流量如何从 sbx 进入容器、哪条路径能绕过 DIRECT 限制）。
- 订阅地址、`GW_SECRET` 只存在 `.env`（本地、600 权限）；排障日志不要打印完整 URL/节点凭据或 secret。
- 首次构建需要网络访问 Docker Hub、Alpine 镜像源和 GitHub；离线机器需预构建/预加载镜像。
- 容器出站若仍被宿主机 TUN 代理劫持，节点可能握手失败；这属于宿主网络问题，不要通过在仓库里启用 TUN 来规避。
