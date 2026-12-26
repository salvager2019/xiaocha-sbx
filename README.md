# 小茶八合一 (XiaoCha 8-in-1)

一条命令，在自己的 VPS 上装好 8 种代理协议服务端。单内核（Mihomo / Clash.Meta v1.19.36+），中文菜单管理，装完直接输出分享链接、聚合订阅和 Clash/Mihomo 客户端配置。

> 本脚本为原创实现，协议配置遵循各协议公开标准与 Mihomo 官方配置格式，未复制任何现有脚本代码。

## 一键安装

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/salvager2019/xiaocha-sbx/main/xiaocha.sh)
```

回车即默认安装。安装时只问两件事：域名（可选，Naive 需要）、是否开启 Argo 临时隧道。

非交互安装（适合录制/批量）：

```bash
XC_NONINTERACTIVE=1 bash xiaocha.sh install
# 可选环境变量:
#   XC_DOMAIN=example.com        域名 (填了才启用 Naive, 自动申请 Let's Encrypt 证书)
#   XC_ARGO=1                    开启 Argo 临时隧道
#   XC_PROTOCOLS=hy2,vless,ss    只装指定协议 (默认 8 个全开)
#   XC_CORE_VERSION=v1.19.36     内核版本 (Naive/数独v2 需 >= v1.19.36)
```

要求：Debian/Ubuntu 或 CentOS/RHEL 系，x86_64 / arm64，root 运行，systemd。

## 协议表

| 协议 | 传输 | 需要域名 | 分享链接 | 说明 |
|---|---|---|---|---|
| Hysteria2 | UDP/QUIC | 否（自签证书） | ✅ | 弱网/长距离首选 |
| TUIC | UDP/QUIC | 否（自签证书） | ✅ | BBR 拥塞控制 |
| VLESS-Reality | TCP | 否 | ✅ | 借真实网站 TLS 身份，无证书 |
| VMess-WS | TCP | 否 | ✅ | 可套 Argo/CDN，IP 被墙保底 |
| AnyTLS | TCP | 否（自签证书） | ✅ | 抗 TLS-in-TLS 特征 |
| Shadowsocks-2022 | TCP+UDP | 否 | ✅ | 2022-blake3-aes-128-gcm |
| NaiveProxy | TCP(H2)+UDP(H3) | **是（正规证书）** | ❌ 无通用格式 | Chromium 网络栈伪装；只在 YAML 里提供 |
| 数独 v2 (tsudoku) | TCP+UDP | 否 | ❌ 无通用格式 | 新协议；只在 YAML 里提供 |

Naive / 数独 v2 没有通用分享链接标准，本脚本不编造链接格式，这两个协议在生成的 `client.yaml` 里，客户端内核需 Mihomo ≥ v1.19.36。

## 菜单

装完后输入 `xc` 打开中文菜单：

```
 1) 安装 / 重装        8) 防火墙端口 (查看/放行)
 2) 查看节点           9) Argo 临时隧道 开/关
 3) 更换全部端口      10) BBR 加速
 4) 更换 UUID 与密码  11) 卸载
 5) 更新内核          12) 协议管理 (删除/恢复某个协议)
 6) 重启服务          13) 修改单个协议端口
 7) 查看运行日志       0) 退出
```

- **删除/恢复协议（菜单 12，v1.3.0 新增）**：删掉的协议从服务端配置和订阅里移除；端口和凭证保留，随时可恢复，恢复后节点原样回来。删 VMess-WS 会一并关掉依赖它的 Argo 隧道；Naive 没配域名时不能恢复。
- **单独改端口（菜单 13，v1.3.0 新增）**：只改一个协议的端口，配置、订阅、分享链接自动更新；会校验端口范围、与其他协议/订阅端口冲突、本机占用。改 VMess-WS 端口时 Argo 隧道目标自动同步。改完记得在云厂商安全组放行新端口。

### NAT / 单端口宿主机用法

宿主机只映射一个端口时，随机端口的直连协议外面进不来，客户端测速会显示 -1，这不是脚本报错。推荐组合：

1. 开启 Argo 临时隧道（菜单 9），用 Argo 的 VMess 节点（走 443 出站，不占映射端口）；
2. 把唯一映射端口给一个直连协议：菜单 13 把该协议端口改成映射端口。注意协议传输类型要和映射一致——映射 UDP 给 Hysteria2/TUIC，映射 TCP 给 VLESS-Reality/VMess-WS；
3. 其余用不上的协议可用菜单 12 删掉，订阅更干净。

VLESS-Reality 走不了 Argo 隧道（Argo 只通 VMess-WS）。

## 装完得到什么

- 各协议分享链接（可直接粘贴导入 v2rayN / Shadowrocket / Clash 等）
- 聚合订阅（base64 整段）
- `/etc/xiaocha/client.yaml`：含全部 8 协议的 Mihomo 客户端配置
- 凭证只存在服务器 `/etc/xiaocha/state.env`（权限 600），不上传任何第三方

## 注意事项

1. **安全组**：云厂商控制台需放行脚本输出的端口（TCP/UDP 分开看）；脚本不会擅自关闭系统防火墙，菜单 8 可选放行 ufw/firewalld。
2. **Naive 必须真域名 + 正规证书**：填域名时脚本用 certbot 自动申请并配置续期同步；没域名自动跳过 Naive，其余 7 个照常。域名需提前解析到服务器且 80 端口可用。
3. **自签证书**：无域名时 Hy2/TUIC/AnyTLS 用自签证书（365 天），客户端链接带 `insecure=1`；介意的话绑域名走正规证书。
4. **Argo 临时隧道**：域名每次重启可能变，菜单 2 查看节点会自动刷新最新域名；适合 IP 被墙时保底，不适合当主力。
5. **凭证保密**：分享链接含全部凭证，不要发到公开场合；泄露后用菜单 4 一键更换。
6. 内核只从 Mihomo 官方 GitHub 发布页下载，并校验版本号。

## 许可证

脚本本体 MIT。Mihomo 内核为 GPL-3.0，由脚本在目标服务器上从官方发布页下载，不随本仓库分发。
