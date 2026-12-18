/**
 * Host proxy client override script (FlClash / Clash Verge Rev / Clash Party).
 *
 * Purpose: when the host client runs TUN mode, make connections whose
 * destination is one of the subscription's proxy node servers go DIRECT.
 * This prevents the host TUN from nesting the container gateway's
 * VLESS/REALITY connection inside another proxy hop.
 *
 * Usage:
 *   FlClash:        工具 -> 进阶配置 -> 脚本 -> 新建脚本，粘贴本文件；然后在配置卡片的扩展中启用。
 *   Clash Verge Rev: 订阅页 -> 全局扩展脚本（或单订阅右键 -> 扩展脚本）粘贴本文件。
 *   Clash Party:     覆写页 -> 新建/导入 JS 覆写，全局或按订阅启用。
 *
 * The script runs every time the client generates a runtime config, so
 * subscription updates and node changes are picked up automatically.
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

    if (/^\d{1,3}(\.\d{1,3}){3}$/.test(server)) {
      bypass.push(`IP-CIDR,${server}/32,DIRECT,no-resolve`);
    } else if (server.includes(":")) {
      bypass.push(`IP-CIDR6,${server}/128,DIRECT,no-resolve`);
    } else {
      bypass.push(`DOMAIN,${server},DIRECT`);
    }
  }

  config.rules = [...bypass, ...(config.rules || [])];
  return config;
}
