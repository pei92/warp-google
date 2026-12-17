# WARP Google IPv4

在 Linux VPS 上用 Cloudflare WARP 分流指定 IPv4 网段的 TCP 流量。脚本会分别测试强制走 WARP 和沿用本机分流规则的 Google 请求，帮助排查 `warp refresh` 显示成功、实际访问仍跳转到 Google 香港的问题。

**已装 VPS值得买原版的用户，请直接用 [升级原版](#升级原版)。** 全新服务器使用 [全新安装](#全新安装)。

## 使用前准备

- 使用 root 登录 VPS，在 Bash 中运行命令。需要 curl、systemd，以及访问 GitHub 和软件源的网络连接。
- 安装逻辑覆盖 Debian、Ubuntu 和部分 RHEL 系发行版。软件源需要提供 Cloudflare WARP、redsocks 和 iptables。尚未在所有发行版实机验证。
- 全新安装会添加软件源、注册 WARP，并创建开机启动的分流服务。请先查看 [脚本源码](./warp-google.sh)。以下命令读取 main 分支当前版本。

## 升级原版

适用于已有 `/usr/local/bin/warp` 和 `/usr/local/bin/warp-google` 的原版安装。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/pei92/warp-google/main/warp-google.sh) upgrade
```

升级会将原管理命令备份到 `/usr/local/bin/warp.before-v4-upgrade`，只替换 `/usr/local/bin/warp`，保留现有 WARP 注册、redsocks 配置、iptables 规则和 IPv6 设置。已有备份时不会覆盖它。

升级后先检测，再决定是否刷新。

```bash
warp status
warp ip
warp test
```

## 全新安装

仅用于尚未安装 WARP 的服务器。安装程序发现已有独立 WARP 客户端时会停止，以免覆盖原配置。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/pei92/warp-google/main/warp-google.sh) install
```

按提示确认后，脚本配置 WARP SOCKS5 端口 `127.0.0.1:40000`、redsocks 端口 `127.0.0.1:12346` 和 `warp-google.service`，最后执行双路径检测。

## 交互菜单

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/pei92/warp-google/main/warp-google.sh)
```

安装或升级完成后，直接输入 `warp` 即可打开菜单。

## 如何判断检测结果

`warp test` 先通过 Cloudflare Trace 确认 WARP IPv4 连接，再请求两次 Google 首页，并检查 iptables 的 OUTPUT 链是否包含 WARP_GOOGLE 入口。

| WARP IPv4 | 本机 IPv4 | 建议 |
| --- | --- | --- |
| 200 | 200 | 两次请求均未触发地区跳转，无需刷新 |
| 302 且含 hkredirect | 任意 | 强制走 WARP 也触发地区跳转，可尝试刷新 |
| 200 | 302 且含 hkredirect | 优先排查本机 DNS、目标网段和 redsocks |
| 429 或跳转到 /sorry/ | 任意 | 遇到请求限制或人机验证，建议稍后重试 |
| 连接失败或其他响应 | 任意 | 先检查代理、网络和服务日志 |

两次 HTTP 200 只表示本次首页检查通过。Trace 显示的出口和地区无法证明 Google 对该 IP 的归属判断。分流入口存在也不能证明某个请求一定命中规则。

## 刷新出口

**刷新会断开 WARP、删除并重新创建设备注册。使用付费或组织账户时请勿执行。** 重注册可能失败，也可能仍分配到相同出口。

```bash
warp refresh 3
```

脚本先检测当前连接。检测通过就直接退出。WARP IPv4 触发地区跳转或风控时，确认后最多尝试指定次数。仅本机路径异常时停止刷新，避免重复注册。省略次数时默认 10 次，允许范围为 1 至 100。

## 管理命令

| 命令 | 用途 |
| --- | --- |
| `warp` | 打开菜单 |
| `warp status` | 查看 WARP 和分流状态 |
| `warp ip` | 查看本机默认 IPv4、WARP IPv4 和 IPv6 |
| `warp test` | 检查 Google 两条 IPv4 访问路径 |
| `warp refresh 3` | 按需重新注册，最多尝试 3 次 |
| `warp start` / `warp stop` / `warp restart` | 启动、停止或重启连接和分流 |
| `warp rollback` | 恢复升级前的管理脚本 |
| `warp uninstall` | 移除本版全新安装的分流服务、配置及管理命令，断开 WARP，保留软件包和注册 |

## 回滚与排查

从原版升级后可运行 `warp rollback`。此操作只恢复管理脚本，无法撤销刷新时的设备重注册。若要卸载原版安装，先回滚，再按原版说明卸载。

查看实际解析地址、规则命中计数和服务日志：

```bash
getent ahostsv4 www.google.com
iptables -t nat -L WARP_GOOGLE -nv
systemctl status warp-google warp-svc --no-pager
journalctl -u warp-google -u warp-svc -n 50 --no-pager
```

## 分流范围

全新安装只处理宿主机 OUTPUT 链中匹配静态 IPv4 网段的 TCP 连接。部分网段包含其他 Google Cloud 服务，这些连接也可能经过 WARP。IPv6、UDP/QUIC 和 Docker 桥接转发流量不在本版新增规则的覆盖范围内。脚本不会自动更新网段。

## 来源

基于 VPS值得买的 [warp-google.sh 1.1.0](https://vpszdm.com/warp-google.sh) 修改。主要改动包括 IPv4 双路径检测、刷新前检查、管理命令备份和回滚。
