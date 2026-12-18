# claude-smg

面向 Docker Sandboxes（sbx）的本地 mihomo 网络网关容器，内置 MetaCubeXD 网页控制台与直连拦截保护。

## 项目定位

- 把订阅配置跑在独立容器里，不依赖宿主机安装 mihomo / Python / 面板；
- 对外只暴露一个前向代理端口（mixed HTTP/SOCKS5）和一个网页控制台端口；
- 强制所有代理流量走指定的 selector 组，禁止在任何组（含 `GLOBAL`）选择 `DIRECT`，禁止切换运行模式到 `direct`；
- 控制台自动登录并只绑定本容器，不提供订阅/配置文件管理（配置由容器启动时根据环境变量生成）；
- 适合作为 sbx、其他沙箱或本地工具的统一代理上游。

## 特性

- 固定版本镜像构建：mihomo `v1.19.35` + MetaCubeXD `v1.280.2` + nginx + curl/jq/python3；
- 仅使用前向代理（`mixed-port: 7890`），**不启用 TUN**，不需要 `/dev/net/tun` 或 `NET_ADMIN`；
- 订阅里的 `rules` 会被强制替换为仅一条 `MATCH,<selector>`，原来的 `DIRECT` / `REJECT` 规则全部失效；
- selector 组自动识别，兼容不同订阅的组名（`节点选择` / `PROXY` / `Proxy` / `代理` / 第一个 `select` 组 / 自动创建）；
- 运行模式默认 `global`，可切换 `rule`，`direct` 不可选；
- nginx + guard 双层边界：任何组（含 `GLOBAL`）选择 `DIRECT` 返回 403，设置 `mode: direct` 返回 403，其余节点/组/模式切换正常放行；
- 网页控制台自动登录（`localStorage` 仅写入本容器 endpoint），刷新不会被其他后端覆盖；
- 订阅输入支持远程 URL，也支持仅本地 YAML 文件（挂载 `./local-config/`，`SUB_URL=file:///run/netgw/local/subscription.yaml`）；
- 容器宿主端口只绑定 `127.0.0.1`，不加入其他 compose 网络；
- 兼容 Docker Desktop（含 Windows）、Colima、OrbStack、Linux Docker Engine（需 Compose v2）；
- 提供 POSIX `gw` 与 Windows PowerShell `gw.ps1` 两个宿主包装脚本，容器内逻辑一致。

## 架构

```mermaid
flowchart LR
  C["代理客户端 / sbx"] -->|"127.0.0.1:17890"| P["容器 dev-netgw:7890<br/>mihomo mixed-port"]
  P --> S["selector 组<br/>节点选择 / 自动识别"]
  S --> N["订阅代理节点"]
  N --> I["Internet"]

  B["浏览器 / API"] -->|"127.0.0.1:19090"| E["容器 nginx :9090"]
  E -->|"/proxies*, /configs"| G["guard 127.0.0.1:9092"]
  G -->|"放行非 DIRECT、rule/global"| M["mihomo controller 127.0.0.1:9091"]
  E -->|"/ui*、WebSocket"| M
  G -.->|"DIRECT / direct 模式 → 403"| X["拒绝"]
```

### 直连拦截机制

| 层 | 行为 |
|---|---|
| `init.py` | 生成配置时丢弃订阅规则，只写 `MATCH,<selector>`；`mode` 只接受 `rule` / `global` |
| `guard.py` | 拦截 `PUT/PATCH /proxies/*` 中 `name: DIRECT`，拦截 `PATCH/PUT /configs` 中 `mode: direct`，返回 403 |
| `nginx` | `/proxies*`、`/configs` 全部转发给 guard；`/ui*` 与 WebSocket 直连内部 controller |
| `netgw` CLI | 拒绝 `./gw mode direct` 和 `./gw node DIRECT`（任意组，包括 `GLOBAL`） |
| `defaults.py` | 启动/重载后把 `GLOBAL` 默认设为 selector 组 |

`./gw raw` 直接访问容器内 `127.0.0.1:9091`，是调试用逃逸口，正常使用不要依赖。

## 快速开始

### 前置准备

1. **Docker 与 Docker Compose v2**：Docker Desktop、OrbStack、Colima 或 Linux Docker Engine 均可；
2. **登录 Docker 账号**：在 Docker Desktop 中 Sign in，或命令行执行 `docker login`，确保能拉取镜像并满足 Docker Sandboxes 的认证要求；
3. **安装 Docker Sandboxes（`sbx`）**：按 Docker 官方文档安装 `sbx` CLI，并用 `sbx --version` / `sbx ls` 确认可用；`./gw up` 会自动写入 `sbx proxy.sandbox`，未安装 `sbx` 时网关仍可启动（也可设置 `GW_SBX_SKIP=1` 跳过自动配置）；
4. **网络条件**：首次构建需要访问 Docker Hub、Alpine 软件源和 GitHub Releases。

> 这套方案把代理网关放在独立容器里，不修改、也不依赖宿主机的 mihomo / FlClash 配置：停掉或删除 `dev-netgw` 不会污染宿主机环境；换机器或切换到新环境时，只需准备 Docker + `sbx` + 仓库与 `.env`，重新执行 `./gw up` 即可复现同一套网关，便于隔离宿主机环境和便携切换环境。

```bash
cp .env.example .env
# 编辑 .env，填写 SUB_URL 与 GW_SECRET（可用 openssl rand -hex 16 生成）

./gw up
./gw status
```

`./gw up` 会自动选择空闲的宿主端口（默认从 `17890` / `19090` 起；记录在 `.gw-ports`），并把 sbx 的 `proxy.sandbox` 指到当前代理端口；若 `GW_PROXY_PORT` / `GW_UI_PORT` 在 `.env` 中显式指定且被占用则直接报错。启动后会打印实际代理地址和 UI 地址，也可用 `./gw url` 查看。已有 sbx 沙箱如需立即切到新代理，执行 `sbx daemon restart`（新沙箱立即生效）；设置 `GW_SBX_SKIP=1` 可跳过自动修改 sbx。

### 只用本地配置文件（没有远程订阅 URL）

把 Clash/mihomo YAML 放到仓库外的 `local-config/subscription.yaml`（目录已在 compose 中只读挂载到容器 `/run/netgw/local`），然后 `.env` 写：

```env
SUB_URL=file:///run/netgw/local/subscription.yaml
GW_SECRET=<随机串>
```

或者目录放到别处，在 `.env` 里指定 `NETGW_LOCAL_DIR=/abs/path/to/dir`。之后 `./gw up` 或 `./gw update` 会从本地文件读取并生成容器内配置（仍会强制执行 `tun.disable`、规则 `MATCH,<selector>`、禁止 `DIRECT` 等约束）。本地 YAML 同样已被 `.gitignore` 排除（`local-config/*` 除 `.gitkeep` 外不入库）。

启动后访问网页控制台：

- 地址：<http://127.0.0.1:${GW_UI_PORT:-19090}/ui/>（`./gw up` 会打印实际选择；无冲突时默认 19090）
- 自动登录到当前容器，无需手填 Secret；
- 如需查看 Secret：`./gw url` 或查看本地 `.env`（不要提交到 git）。

### 使用建议：浏览器隔离

- 建议使用**指纹浏览器**（或为每个环境单独创建独立的浏览器 profile）访问控制台、登录页面和多账号环境：每个环境隔离 Cookie、缓存、`localStorage` 与浏览器指纹；
- MetaCubeXD 会自动把当前容器 endpoint 写入当前浏览器 profile 的 `localStorage.endpointList`，独立 profile 可以避免与宿主其他 mihomo 面板或不同网关环境互相覆盖、串登录；
- 指纹浏览器不是网关运行的硬性依赖；浏览器访问 `127.0.0.1:<GW_UI_PORT>/ui/` 仍只与本机容器通信，不会改变代理链路。

如果 Docker context 不是当前默认：

```bash
DOCKER_CONTEXT=colima ./gw up
DOCKER_CONTEXT=default ./gw up
```

## Windows 使用

要求：Windows 上的 Docker Desktop（Linux 容器模式 / WSL2 后端）+ Compose v2。

- PowerShell（推荐）：先准备 `.env`（UTF-8 无 BOM）

  ```powershell
  Copy-Item .env.example .env
  # 编辑 .env，填写 SUB_URL 与 GW_SECRET
  .\gw.ps1 up
  .\gw.ps1 status
   ```

   Windows 版同样会自动选择空闲端口、写入 `.gw-ports`，并在检测到 `sbx` 时把 `proxy.sandbox` 指到实际代理端口（`GW_SBX_SKIP=1` 可跳过）。

  如果 PowerShell 执行策略阻止脚本：

  ```powershell
  powershell -ExecutionPolicy Bypass -File .\gw.ps1 up
  ```

- CMD：使用 `gw.cmd`（内部调用 PowerShell 并绕过执行策略），命令参数与 `gw` 一致：

  ```bat
  gw.cmd up
  gw.cmd status
  ```

  也可以直接调用 Docker：

  ```bat
  docker compose --env-file .env -f compose.yml up -d --build
  docker exec -i dev-netgw netgw status
  ```

- Git Bash 可直接执行 POSIX 版的 `./gw up`（路径会以 MSYS 形式传给 Docker CLI）；
- WSL2 可直接执行 POSIX 版的 `./gw up`（需 Docker 集成到该 WSL 发行版）。

说明：
- 文中的“命令在容器内由 `/usr/local/bin/netgw` 执行”指镜像里的 Linux 路径：`gw`/`gw.ps1`/`gw.cmd` 只负责调本机 `docker`（`docker compose` 构建/启停、`docker exec` 进入容器），真正的 `status/nodes/mode/update/...` 逻辑和依赖（curl/jq/python3）都在容器内，Windows 宿主不需要安装这些工具；
- Docker Desktop 的 `127.0.0.1` 是 Windows 宿主回环，浏览器打开 `http://127.0.0.1:19090/ui/` 即可；
- 镜像基于多架构 tag（arm64/amd64），Windows x64 会自动拉取 linux/amd64；
- 若 Docker 主机是远程 Linux，端口访问需要 SSH 转发，与宿主操作系统无关。

## CLI

```bash
./gw up                      # 自动选端口、构建并启动容器；同步 sbx proxy.sandbox
./gw sbx                     # 只重新设置 sbx proxy.sandbox 指向当前代理端口
./gw down                    # 停止并删除容器
./gw restart                 # 重启容器
./gw build                   # 仅构建镜像
./gw logs                    # 跟踪容器日志
./gw status                  # 查看 mihomo 版本、模式、分组当前选择
./gw groups                  # 列出代理组当前选择
./gw nodes [group]           # 列出指定组节点（默认 selector 组）
./gw node <名字|序号> [group] # 切换节点/组（禁止选择 DIRECT）
./gw mode [rule|global]      # 查看或切换运行模式（禁止 direct）
./gw url                     # 输出 UI/API 地址和 Secret
./gw test [url]              # 通过容器代理测试请求
./gw delay [group]           # 测试当前节点延迟
./gw update                  # 重新拉取订阅、校验配置并 reload
./gw reload                  # 仅 reload 当前配置
./gw raw <METHOD> <path> [json]  # 直接调用内部 mihomo REST API
```

`./gw`（Windows 为 `.\gw.ps1`）只是宿主侧包装脚本：它调用本机 `docker` 执行 `docker compose` 或 `docker exec -i dev-netgw netgw ...`；管理逻辑实际运行在容器的 `/usr/local/bin/netgw` 中，依赖已随镜像构建，宿主只需 Docker + Compose v2。

## 环境变量

在 `.env` 中配置（参考 `.env.example`）：

| 变量 | 默认值 | 说明 |
|---|---|---|
| `SUB_URL` | 必填 | Clash/mihomo 订阅 YAML 地址；支持 `https://...` 或 `file:///run/netgw/local/subscription.yaml` |
| `GW_SECRET` | 必填 | REST API / 网页面板 Secret |
| `GW_MODE` | `global` | 运行模式：`global` 或 `rule`，`direct` 会被忽略并回退 |
| `GW_GLOBAL_GROUP` | 自动 | 优先使用的 selector 组名；订阅里不存在时忽略 |
| `GW_DEFAULT_NODE` | 空 | 启动时在 selector 组中默认选中的节点名 |
| `GW_MIXED_PORT` | `7890` | 容器内 mixed 代理端口 |
| `GW_CTL_PORT` | `9091` | 容器内 mihomo controller 端口（仅监听 127.0.0.1） |
| `GW_EDGE_PORT` | `9090` | 容器内 nginx 对外端口（映射宿主 `GW_UI_PORT`，默认 19090） |
| `GW_GUARD_PORT` | `9092` | 容器内 guard 端口（仅监听 127.0.0.1） |
| `GW_PROXY_PORT` | 自动 | 宿主侧代理端口（默认尝试 `17890`，被占用时自动递增）；显式设置且被占用时报错 |
| `GW_UI_PORT` | 自动 | 宿主侧 UI/API 端口（默认尝试 `19090`）；调用 `gw up` 时写入容器用于自动登录 endpoint；显式设置且被占用时报错 |
| `NETGW_LOCAL_DIR` | `./local-config` | 本地 YAML 配置目录，只读挂载到容器 `/run/netgw/local` |
| `GW_SBX_SKIP` | 空 | 设为 `1` 时 `gw up` 不自动修改 `sbx settings proxy.sandbox`（环境变量或 `.env` 均可） |

## 配置生成规则

`netgw-build/init.py` 在每次容器启动及 `./gw update` 时执行：

1. 下载 `SUB_URL` 的 YAML 订阅；
2. 强制写入/覆盖：
   - `mixed-port: 7890`、`allow-lan: true`、`bind-address: "*"`
   - `external-controller: 127.0.0.1:9091`
   - `external-ui: /root/.config/mihomo/ui`
   - `tun.enable: false`
   - `mode`: 仅允许 `rule` / `global`（来自 `GW_MODE`；订阅自带的 `direct` 会被改为 `rule`）
   - `rules`: 仅一条 `MATCH,<selector>`
3. 自动识别 selector 组并写入 `/root/.config/mihomo/selector_group`：
   - 若 `GW_GLOBAL_GROUP` 存在且订阅中存在该组，优先使用；
   - 否则依次尝试 `节点选择` → `PROXY` → `Proxy` → `代理`；
   - 再否则取第一个 `type: select` 组 → 第一个组；
   - 如果订阅只有 `proxies` 没有 `proxy-groups`，自动创建名为 `节点选择` 的 select 组；
4. 生成 nginx 配置（`/etc/nginx/http.d/default.conf`）和 MetaCubeXD 的 `ui/config.js`；
5. `defaults.py` 在 API 就绪后把 `GLOBAL` 默认设到 selector 组（只设置一次，不再后台轮询覆盖）。

## 宿主 TUN 共存（可选覆写脚本）

宿主代理客户端开启 TUN 时，可能需要让“容器网关到代理节点”的连接在宿主侧直连，否则会被宿主 TUN 二次代理并可能出现 TLS/REALITY 握手失败。**不要直接修改订阅 YAML**；请把 `host/mihomo-override.js` 配置为客户端的 JavaScript 覆写脚本并启用。

本仓库提供的是 mihomo 客户端常见的 JavaScript 覆写脚本格式（入口为 `function main(config) { ... return config; }`）。它不是所有客户端都通用：不同软件的覆写入口、格式和支持情况不一样，下面按客户端列出参考做法，**具体以所用客户端版本和官方文档为准**：

| 客户端 | 本 JS 脚本支持情况 | 配置参考 |
|---|---|---|
| **FlClash**（v0.8.85+） | 支持 JS 覆写脚本 | 工具 → 进阶配置 → 脚本 → 新建脚本，粘贴 `host/mihomo-override.js`；再回配置页打开目标配置的「扩展」，选择该脚本并应用 |
| **Clash Verge Rev** | 支持 JS 扩展脚本 | 订阅页底部「全局扩展脚本」→ 编辑文件，粘贴脚本并保存；或右键单个订阅选择「扩展脚本」；全局扩展脚本与订阅扩展脚本可同时生效 |
| **Clash Party**（原 Mihomo Party） | 支持 JavaScript 覆写 | 左侧「覆写」→ 新建/导入 JavaScript 覆写并粘贴脚本；再进入「订阅管理」→ 目标订阅「编辑信息」→「覆写」中选中并保存 |
| **Clash Nyanpasu 2.0** | 支持 JavaScript transform | 在 Profiles / Transforms 中新建 JavaScript 变换，粘贴 `main(config)` 脚本并绑定到目标订阅；也兼容 `export default function main(config)` 写法 |
| **Sparkle** | 当前文档为 YAML 覆写 | 不能直接粘贴本 JS 脚本；需按 Sparkle 的 YAML 覆写格式改写等价规则，或关闭宿主 TUN |
| **其他客户端**（ClashX 系列、移动端、闭源/iOS 客户端等） | 以实际版本为准 | 先确认客户端是否存在 JavaScript/JS 覆写入口；只支持 YAML/Merge/模块语法的客户端不能直接套用本脚本，需改写为对应格式或关闭宿主 TUN |

脚本在客户端每次生成运行配置时自动执行，把订阅中所有节点 `server` 的 `DIRECT` 规则插到 `config.rules` 最前面，订阅更新和节点变化后仍然生效。脚本只依赖 `config.proxies` 与 `config.rules`，但仍需目标客户端支持上述 JS 覆写入口；配置后请在客户端运行时配置中确认规则头部出现对应 `DIRECT` 规则。

配置后在宿主验证（TUN 保持开启）：

```bash
curl -sS --max-time 20 -x http://127.0.0.1:17890 https://api.ipify.org
```

返回出口 IP 即正常；容器日志不应再出现 `REALITY authentication failed`。若仍失败，只能关闭宿主 TUN 或改用不受 TUN 管辖的出口。

## 沙箱 DNS/UDP/IPv6 隔离（可选 v3 kit）

`kit/net-isolate/` 以 v3 mixin 形式提供，用于让 sbx 沙箱的本地 DNS、UDP、IPv6 不能绕过容器网关：

- `net-isolate.yaml`：声明 `com.docker.sandbox/lifecycle@1` startup hook，以 root 执行；
- `net-isolate.sh`：动态解析 `gateway.docker.internal` 的 IPv4 写入 `/etc/hosts`，然后用 `iptables` 拒绝非 loopback UDP 与 TCP 53，并用 `ip6tables` 将 OUTPUT 设为 DROP（仅允许 loopback）。

校验和创建/添加：

```bash
sbx kit validate ./kit/net-isolate
sbx create --name my-sandbox --kit ./kit/net-isolate shell
# 已有支持重建的沙箱：
sbx kit add my-sandbox ./kit/net-isolate
# 旧版本创建的沙箱若提示 not recreate-aware，需要重建，不能直接 kit add：
# sbx rm <sandbox> && sbx create --name <sandbox> --kit ./kit/net-isolate claude
```

验证要点：

- 启动日志：`/var/log/sbx-kit-startup.log` 应包含 startup hook 执行成功；
- `iptables -S OUTPUT`：存在 UDP REJECT、TCP 53 REJECT；
- `ip6tables -S OUTPUT`：`-P OUTPUT DROP`，仅允许 loopback；
- `getent hosts api.anthropic.com`：配置后应解析失败（正常 HTTPS 仍经 HTTP_PROXY 访问）；
- 容器重启后规则应自动恢复；startup hook 与 agent 并行执行，需要确保在 agent 启动前生效时，可同时使用 `sc` 启动注入脚本。

## 卸载

仓库/部署目录提供一键清理脚本：

```bash
./uninstall --dry-run     # 只打印将执行的动作
./uninstall               # 确认后清理容器、镜像、.gw-ports、sbx proxy.sandbox
./uninstall --yes         # 非交互执行
./uninstall --purge --yes # 额外删除 .env 和 local-config/
./uninstall --sbx-proxy http://127.0.0.1:7890 --yes  # 不取消原代理，改为恢复指定值
```

Windows：

```powershell
.\uninstall.ps1 --dry-run
.\uninstall.ps1
.\uninstall.cmd --purge --yes
```

默认清理范围：

- 停止并删除 `dev-netgw` 容器、compose 项目网络；
- 删除镜像 `dev-netgw:local`（保留用 `--keep-image`）；
- 删除 `.gw-ports`；
- 若 `sbx settings get proxy.sandbox` 等于 `http://127.0.0.1:<网关端口>`，取消该设置（或使用 `--sbx-proxy` 恢复指定代理），并提示对已有沙箱执行 `sbx daemon restart`；
- **不会**删除 `.env`、`local-config/`（除非 `--purge`），也不会修改宿主代理客户端里的覆写脚本；请在宿主代理客户端中手动停用或删除 `mihomo-override.js` 对应的脚本/扩展（具体入口因客户端而异）。
- 清理后如需回退到本机代理客户端（如 FlClash）：`sbx settings set proxy.sandbox http://127.0.0.1:7890 && sbx daemon restart`。

 ## 目录结构

脚本按职责分为三层：根目录只保留三端用户入口（`gw*` / `uninstall*`），`netgw-build/` 是容器镜像内运行时，`kit/` 与 `host/` 是可选配套资产；容器内逻辑不散落到宿主脚本中。

| 平台 | 管理入口 | 卸载入口 | 说明 |
|---|---|---|---|
| macOS / Linux | `./gw` | `./uninstall` | POSIX `sh`，无额外宿主依赖 |
| Windows PowerShell | `.\gw.ps1` | `.\uninstall.ps1` | 与 POSIX 命令集合保持一致 |
| Windows CMD | `gw.cmd` | `uninstall.cmd` | 薄包装，转发到对应 PowerShell 脚本并传递退出码 |

`uninstall*` 保持独立实现，不依赖 `gw` 或 `.env` 存在，便于在容器/配置异常时直接清理；`gw` 与 `gw.ps1` 修改时需同步维护。

```text
.
├── compose.yml           # dev-netgw 服务定义（环境变量替换，禁止内置凭据）
├── .env.example          # 环境变量示例
├── local-config/         # 本地 YAML 配置目录（只读挂载到容器 /run/netgw/local，*.yaml 不入库）
├── .gitignore            # 忽略 .env / credentials.md 等敏感文件
├── gw                    # Linux/macOS POSIX CLI 包装（Compose / docker exec）
├── gw.ps1                # Windows PowerShell 等价包装脚本
├── gw.cmd                # Windows CMD 包装（调用 gw.ps1，绕过执行策略）
├── uninstall             # Linux/macOS 清理脚本
├── uninstall.ps1         # Windows PowerShell 清理脚本
├── uninstall.cmd         # Windows CMD 包装（调用 uninstall.ps1）
├── kit/
│   └── net-isolate/     # v3 mixin kit：DNS/UDP/IPv6 隔离（startup hook）
├── host/
│   └── mihomo-override.js # 宿主 mihomo 客户端 JS 覆写脚本：节点 server 走 DIRECT，避免宿主 TUN 二次代理
├── README.md
├── AGENTS.md             # AI/协作者项目规则
├── CLAUDE.md             # Claude Code 速查入口
└── netgw-build/
    ├── Dockerfile        # mihomo + nginx + python/curl/jq + MetaCubeXD
    ├── init.py           # 拉订阅 → 生成 config.yaml、nginx 配置、UI 自动登录配置
    ├── defaults.py       # API 就绪后设置 GLOBAL 默认选择
    ├── guard.py          # 127.0.0.1:9092 API guard，拦截 DIRECT/direct 模式
    ├── entrypoint.sh     # 启动 mihomo、nginx、guard、defaults，转发信号
    └── netgw             # 容器内 CLI
```

## 安全说明

- `.env`、`credentials.md` 已被 `.gitignore` 忽略，**不要提交订阅地址、节点凭据或 `GW_SECRET`**；
- 网页 `config.js` 每次加载都会把本容器 endpoint 写入浏览器 `localStorage.endpointList`，手动添加的其他后端刷新后会被覆盖；
- 宿主代理/UI 端口只绑定 `127.0.0.1`（默认 17890 / 19090，由 `gw` 自动选择或显式配置）；容器不接入其他 compose 网络；
- `DIRECT` 拦截发生在 API guard 层，不依赖前端隐藏；但 `./gw raw` 和容器内 root 访问内部端口 `9091` 属于受信任运维通道；
- 容器内未启用 TUN；如果只是容器内少数命令需要代理，可设置 `HTTP_PROXY=http://127.0.0.1:7890` 或使用 `curl -x`。

## 限制与排障

- **首次构建需要联网**：拉取 Docker Hub 基础镜像、Alpine 包和 GitHub 上固定版本的 MetaCubeXD；
- **宿主代理/VPN 的 TUN 模式可能干扰容器出站**：若容器内 mihomo 连接代理节点出现 TLS/REALITY 握手失败，检查宿主 TUN 是否劫持了容器/虚拟机流量。推荐在支持 JavaScript 覆写的宿主客户端中，把 `host/mihomo-override.js` 配置为覆写脚本并启用，让代理节点的连接走直连（FlClash、Clash Verge Rev、Clash Party、Clash Nyanpasu 等各有自己的入口和格式，不能一概而论，详见「宿主 TUN 共存（可选覆写脚本）」中的分客户端说明）。只支持 YAML 覆写或不支持 JS 覆写的客户端不能直接使用本脚本，需要改写为对应格式，或关闭宿主 TUN / 改用不受 TUN 管辖的出口；
- **远程 Docker 主机**：`127.0.0.1:19090` 是 Docker 主机的回环地址，需要 SSH 端口转发才能从本机浏览器访问；
- **端口冲突**：`GW_PROXY_PORT` / `GW_UI_PORT` 默认从 17890 / 19090 起自动寻找空闲端口并记录到 `.gw-ports`；显式配置且被占用时会报错，改 `.env` 中对应值或删除显式配置即可（`init.py` 会自动登录到实际 `GW_UI_PORT`）；
- **Windows**：PowerShell 用 `.\gw.ps1`，CMD 用 `gw.cmd`，或直接调用 `docker compose` / `docker exec`；`.env` 建议 UTF-8 无 BOM；需要 Docker Desktop 的 Linux 容器模式；
- **网页模式切换**：`rule` ↔ `global` 可通过网页或 `./gw mode` 切换；`direct` 在 guard 与 CLI 层均被拒绝；
- **订阅规则**：如需自定义分流，需要修改 `init.py` 的规则生成逻辑，当前默认只保留 `MATCH,<selector>`。
