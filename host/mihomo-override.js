/**
 * Host proxy client JS override script for mihomo clients supporting main(config).
 *
 * Purpose: when the host client runs TUN mode, make connections whose
 * destination is one of the subscription's proxy node servers go DIRECT.
 * This prevents the host TUN from nesting the container gateway's
 * VLESS/REALITY connection inside another proxy hop.
 *
 * Compatibility: clients and menu paths differ; support is not universal.
 *   FlClash:        工具 -> 进阶配置 -> 脚本 -> 新建脚本，粘贴本文件；再在配置卡片的扩展中启用。
 *   Clash Verge Rev: 订阅页 -> 全局扩展脚本（或单订阅右键 -> 扩展脚本）粘贴并启用。
 *   Clash Party:     左侧覆写页 -> 新建/导入 JavaScript 覆写；在订阅编辑信息的覆写中选中。
 *   Clash Nyanpasu: Profiles / Transforms -> JavaScript transform，粘贴并绑定到目标订阅（2.0+）。
 *   其他客户端请先确认是否支持 JavaScript/JS 覆写入口；仅支持 YAML 覆写的客户端不能直接使用本文件。
 *   See README.md「宿主 TUN 共存（可选覆写脚本）」for per-client instructions.
 *
 * The script runs every time the client generates a runtime config, so
 * subscription updates and node changes are picked up automatically.
 *
 * 中文简述：把订阅中每个代理节点的 server 地址放到规则最前面并设为 DIRECT，
 * 防止宿主 TUN 再次劫持容器网关访问节点（避免 REALITY/TLS 握手失败）。
 */
function main(config) {
  const bypass = [];
  const seen = new Set();

  for (const p of config.proxies || []) {
    if (!p || typeof p.server !== "string") continue;

    let server = p.server.trim();
    if (!server) continue;
    // Strip brackets around an IPv6 literal: [2001:db8::1] -> 2001:db8::1
    if (server.startsWith("[") && server.endsWith("]")) {
      server = server.slice(1, -1);
    }

    if (seen.has(server)) continue;
    seen.add(server);

    // 按 IPv4 / IPv6 / 域名生成对应的直连规则；no-resolve 避免额外 DNS 解析。
    if (/^\d{1,3}(\.\d{1,3}){3}$/.test(server)) {
      bypass.push(`IP-CIDR,${server}/32,DIRECT,no-resolve`);
    } else if (server.includes(":")) {
      bypass.push(`IP-CIDR6,${server}/128,DIRECT,no-resolve`);
    } else {
      bypass.push(`DOMAIN,${server},DIRECT`);
    }
  }

  // 直连规则放在最前，保证优先于订阅原有规则。
  config.rules = [...bypass, ...(config.rules || [])];
  return config;
}
