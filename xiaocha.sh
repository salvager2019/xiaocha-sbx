#!/usr/bin/env bash
# 小茶八合一 (XiaoCha 8-in-1) — 多协议代理服务端一键安装脚本
# 内核: Mihomo (Clash.Meta) 单内核, 8 种协议入站
# 协议: Hysteria2 / TUIC / VLESS-Reality / VMess-WS / AnyTLS / Shadowsocks-2022 / NaiveProxy / Sudoku v2
# 用法: bash xiaocha.sh            进入中文菜单
#       bash xiaocha.sh install    非交互安装 (可用环境变量定制, 见 README)
# 本脚本为原创实现, 协议配置遵循各协议公开标准与 Mihomo 官方配置格式。
set -uo pipefail

XC_VERSION="1.3.0"
CORE_VERSION="${XC_CORE_VERSION:-v1.19.36}"   # Mihomo 版本, Naive/Sudoku v2 需 >= v1.19.36
BASE_DIR="/etc/xiaocha"
BIN_DIR="/usr/local/bin"
CORE_BIN="$BIN_DIR/mihomo"
STATE_FILE="$BASE_DIR/state.env"
SERVER_YAML="$BASE_DIR/server.yaml"
CLIENT_YAML="$BASE_DIR/client.yaml"
LINKS_FILE="$BASE_DIR/links.txt"
SERVICE="xiaocha"
ARGO_SERVICE="xiaocha-argo"
SUB_SERVICE="xiaocha-sub"
SUB_ROOT="$BASE_DIR/subroot"
REALITY_SNI="${XC_REALITY_SNI:-www.microsoft.com}"
CERT_CN="${XC_CERT_CN:-www.bing.com}"

red()   { printf '\033[31m%s\033[0m\n' "$*"; }
green() { printf '\033[32m%s\033[0m\n' "$*"; }
yellow(){ printf '\033[33m%s\033[0m\n' "$*"; }
info()  { printf '%s\n' "$*"; }
die()   { red "错误: $*"; exit 1; }

need_root() { [ "$(id -u)" = "0" ] || die "请用 root 运行 (sudo bash xiaocha.sh)"; }

rand_port() { # 10000-60000 随机, 避开已用
  local p
  while :; do
    p=$(( (RANDOM % 50000) + 10000 ))
    ss -tuln 2>/dev/null | grep -q ":$p " || { echo "$p"; return; }
  done
}
rand_pass() { head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 16; }
gen_uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then cat /proc/sys/kernel/random/uuid;
  else python3 -c 'import uuid;print(uuid.uuid4())'; fi
}
b64() { printf '%s' "$1" | base64 -w0; }
urlenc() { printf '%s' "$1" | sed 's/:/%3A/g; s/@/%40/g; s/\//%2F/g; s/ /%20/g'; }

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *) die "不支持的架构: $(uname -m) (仅 x86_64 / arm64)" ;;
  esac
}

install_deps() {
  local miss=""
  for c in curl openssl ss systemctl; do command -v "$c" >/dev/null 2>&1 || miss="$miss $c"; done
  [ -z "$miss" ] && return 0
  info "安装依赖:$miss"
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -y >/dev/null 2>&1 && apt-get install -y curl openssl iproute2 ca-certificates >/dev/null 2>&1
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y curl openssl iproute ca-certificates >/dev/null 2>&1
  elif command -v yum >/dev/null 2>&1; then
    yum install -y curl openssl iproute ca-certificates >/dev/null 2>&1
  fi
  for c in curl openssl; do command -v "$c" >/dev/null 2>&1 || die "缺少 $c 且自动安装失败, 请手动安装后重试"; done
}

download_core() {
  local arch asset url tmp ver
  arch=$(detect_arch)
  asset="mihomo-linux-${arch}-${CORE_VERSION}.gz"
  url="https://github.com/MetaCubeX/mihomo/releases/download/${CORE_VERSION}/${asset}"
  tmp=$(mktemp -d)
  info "下载 Mihomo 内核 ${CORE_VERSION} (${arch}) ..."
  curl -fL --retry 3 -o "$tmp/core.gz" "$url" || die "内核下载失败: $url"
  gzip -dc "$tmp/core.gz" > "$tmp/mihomo" || die "内核解压失败"
  chmod +x "$tmp/mihomo"
  ver=$("$tmp/mihomo" -v 2>/dev/null | head -1)
  case "$ver" in
    *"${CORE_VERSION#v}"*) : ;;
    *) rm -rf "$tmp"; die "内核版本校验失败, 期望 ${CORE_VERSION}, 实际: $ver" ;;
  esac
  install -m 755 "$tmp/mihomo" "$CORE_BIN"
  rm -rf "$tmp"
  green "内核就绪: $ver"
}

# ---------- 状态 ----------
# state.env 保存全部凭证与端口, 权限 600, 只存在本机
load_state() { [ -f "$STATE_FILE" ] && . "$STATE_FILE"; }
save_state() {
  mkdir -p "$BASE_DIR"; chmod 700 "$BASE_DIR"
  cat > "$STATE_FILE" <<EOF
UUID="$UUID"
PASSWORD="$PASSWORD"
SS_PASSWORD="$SS_PASSWORD"
REALITY_PRIVATE="$REALITY_PRIVATE"
REALITY_PUBLIC="$REALITY_PUBLIC"
SHORT_ID="$SHORT_ID"
SUDOKU_SERVER_KEY="$SUDOKU_SERVER_KEY"
SUDOKU_SERVER_PUB="$SUDOKU_SERVER_PUB"
SUDOKU_USER_CRED="$SUDOKU_USER_CRED"
SUDOKU_CLIENT_KEY="$SUDOKU_CLIENT_KEY"
WS_PATH="$WS_PATH"
DOMAIN="${DOMAIN:-}"
ARGO="${ARGO:-0}"
ARGO_DOMAIN="${ARGO_DOMAIN:-}"
PROTOCOLS="$PROTOCOLS"
PORT_HY2="$PORT_HY2"
PORT_TUIC="$PORT_TUIC"
PORT_VLESS="$PORT_VLESS"
PORT_VMESS="$PORT_VMESS"
PORT_ANYTLS="$PORT_ANYTLS"
PORT_SS="$PORT_SS"
PORT_NAIVE="$PORT_NAIVE"
PORT_SUDOKU="$PORT_SUDOKU"
SUB_PORT="${SUB_PORT:-}"
SUB_TOKEN="${SUB_TOKEN:-}"
EOF
  chmod 600 "$STATE_FILE"
}
has_proto() { case ",$PROTOCOLS," in *",$1,"*) return 0;; *) return 1;; esac; }

gen_secrets() {
  UUID=$(gen_uuid)
  PASSWORD=$(rand_pass)
  SS_PASSWORD=$(head -c 16 /dev/urandom | base64 -w0)
  WS_PATH="/xc-$(rand_pass | head -c 8)"
  SHORT_ID=$(head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')
  local out
  out=$("$CORE_BIN" generate reality-keypair)
  REALITY_PRIVATE=$(printf '%s\n' "$out" | awk -F': ' '/PrivateKey/{print $2}')
  REALITY_PUBLIC=$(printf '%s\n' "$out" | awk -F': ' '/PublicKey/{print $2}')
  out=$("$CORE_BIN" generate sudoku-v2-keypair)
  SUDOKU_SERVER_KEY=$(printf '%s\n' "$out" | awk -F': ' '/^PrivateKey/{print $2}')
  SUDOKU_SERVER_PUB=$(printf '%s\n' "$out" | awk -F': ' '/^PublicKey/{print $2}')
  out=$("$CORE_BIN" generate sudoku-v2-user)
  SUDOKU_CLIENT_KEY=$(printf '%s\n' "$out" | awk -F': ' '/^PrivateKey/{print $2}')
  SUDOKU_USER_CRED=$(printf '%s\n' "$out" | awk -F': ' '/^Credential/{print $2}')
  [ -n "$REALITY_PRIVATE" ] && [ -n "$SUDOKU_SERVER_KEY" ] || die "密钥生成失败, 内核版本可能过旧 (需 >= v1.19.36)"
}

gen_ports() {
  PORT_HY2=$(rand_port); PORT_TUIC=$(rand_port); PORT_VLESS=$(rand_port)
  PORT_VMESS=$(rand_port); PORT_ANYTLS=$(rand_port); PORT_SS=$(rand_port)
  PORT_NAIVE=$(rand_port); PORT_SUDOKU=$(rand_port)
}

# ---------- 证书 ----------
# 无域名: 自签证书 (CN=CERT_CN, 365 天; 超过 398 天会被 Chromium 系客户端拒绝)
# 有域名: certbot 申请正规证书, Naive 必须用正规证书
setup_cert() {
  CERT_FILE="$BASE_DIR/cert.pem"; KEY_FILE="$BASE_DIR/key.pem"; CERT_SNI="$CERT_CN"; SKIP_VERIFY="true"
  if [ -n "${DOMAIN:-}" ]; then
    if request_acme_cert "$DOMAIN"; then
      CERT_SNI="$DOMAIN"; SKIP_VERIFY="false"
      green "域名证书就绪: $DOMAIN"
      return 0
    fi
    yellow "域名证书申请失败, 回退自签证书; Naive 将不启用 (需正规证书)"
    DOMAIN=""
  fi
  if [ ! -f "$CERT_FILE" ]; then
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
      -keyout "$KEY_FILE" -out "$CERT_FILE" -days 365 -nodes \
      -subj "/CN=$CERT_CN" >/dev/null 2>&1 || die "自签证书生成失败"
    chmod 600 "$KEY_FILE"
  fi
}

request_acme_cert() {
  local domain="$1"
  command -v certbot >/dev/null 2>&1 || {
    if command -v apt-get >/dev/null 2>&1; then apt-get install -y certbot >/dev/null 2>&1;
    elif command -v dnf >/dev/null 2>&1; then dnf install -y certbot >/dev/null 2>&1; fi
  }
  command -v certbot >/dev/null 2>&1 || { yellow "未找到 certbot, 无法自动申请证书"; return 1; }
  info "为 $domain 申请 Let's Encrypt 证书 (需域名已解析到本机, 80 端口可用)..."
  certbot certonly --standalone --non-interactive --agree-tos \
    --register-unsafely-without-email -d "$domain" >/dev/null 2>&1 || return 1
  cp "/etc/letsencrypt/live/$domain/fullchain.pem" "$BASE_DIR/cert.pem"
  cp "/etc/letsencrypt/live/$domain/privkey.pem" "$BASE_DIR/key.pem"
  chmod 600 "$BASE_DIR/key.pem"
  # 续期后自动同步并重启
  mkdir -p /etc/letsencrypt/renewal-hooks/deploy
  cat > /etc/letsencrypt/renewal-hooks/deploy/xiaocha.sh <<EOF
#!/bin/sh
cp "/etc/letsencrypt/live/$domain/fullchain.pem" "$BASE_DIR/cert.pem"
cp "/etc/letsencrypt/live/$domain/privkey.pem" "$BASE_DIR/key.pem"
chmod 600 "$BASE_DIR/key.pem"
systemctl restart $SERVICE 2>/dev/null || true
EOF
  chmod +x /etc/letsencrypt/renewal-hooks/deploy/xiaocha.sh
  return 0
}

# ---------- 配置生成 ----------
gen_server_yaml() {
  {
    echo "mode: rule"
    echo "log-level: info"
    echo "listeners:"
    if has_proto hy2; then cat <<EOF
  - name: hy2-in
    type: hysteria2
    listen: 0.0.0.0
    port: $PORT_HY2
    users:
      xiaocha: $PASSWORD
    certificate: $BASE_DIR/cert.pem
    private-key: $BASE_DIR/key.pem
EOF
    fi
    if has_proto tuic; then cat <<EOF
  - name: tuic-in
    type: tuic
    listen: 0.0.0.0
    port: $PORT_TUIC
    users:
      $UUID: $PASSWORD
    certificate: $BASE_DIR/cert.pem
    private-key: $BASE_DIR/key.pem
    congestion-controller: bbr
EOF
    fi
    if has_proto vless; then cat <<EOF
  - name: vless-in
    type: vless
    listen: 0.0.0.0
    port: $PORT_VLESS
    users:
      - uuid: $UUID
        flow: xtls-rprx-vision
    reality-config:
      dest: $REALITY_SNI:443
      private-key: $REALITY_PRIVATE
      short-id: ["$SHORT_ID"]
      server-names: [$REALITY_SNI]
EOF
    fi
    if has_proto vmess; then cat <<EOF
  - name: vmess-in
    type: vmess
    listen: 0.0.0.0
    port: $PORT_VMESS
    users:
      - uuid: $UUID
    ws-path: $WS_PATH
EOF
    fi
    if has_proto anytls; then cat <<EOF
  - name: anytls-in
    type: anytls
    listen: 0.0.0.0
    port: $PORT_ANYTLS
    users:
      xiaocha: $PASSWORD
    certificate: $BASE_DIR/cert.pem
    private-key: $BASE_DIR/key.pem
EOF
    fi
    if has_proto ss; then cat <<EOF
  - name: ss-in
    type: shadowsocks
    listen: 0.0.0.0
    port: $PORT_SS
    cipher: 2022-blake3-aes-128-gcm
    password: "$SS_PASSWORD"
    udp: true
EOF
    fi
    if has_proto naive; then cat <<EOF
  - name: naive-in
    type: naive
    listen: 0.0.0.0
    port: $PORT_NAIVE
    users:
      - username: xiaocha
        password: $PASSWORD
    network: [tcp, udp]
    certificate: $BASE_DIR/cert.pem
    private-key: $BASE_DIR/key.pem
EOF
    fi
    if has_proto sudoku; then cat <<EOF
  - name: sudoku-in
    type: sudoku
    listen: 0.0.0.0
    port: $PORT_SUDOKU
    key: "$SUDOKU_SERVER_KEY"
    users:
      - key: "$SUDOKU_USER_CRED"
EOF
    fi
    echo "proxies: []"
    echo "proxy-groups: []"
    echo "rules:"
    echo "  - MATCH,DIRECT"
  } > "$SERVER_YAML"
  chmod 600 "$SERVER_YAML"
}

public_ip() {
  local ip
  ip=$(curl -s4 --max-time 5 https://api.ipify.org 2>/dev/null)
  [ -n "$ip" ] || ip=$(curl -s4 --max-time 5 https://ifconfig.me 2>/dev/null)
  [ -n "$ip" ] || ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  echo "${ip:-YOUR_SERVER_IP}"
}

gen_client_yaml() {
  local ip="$1" names=""
  {
    echo "# 小茶八合一 客户端配置 (Mihomo / Clash.Meta 内核 >= v1.19.36)"
    echo "mixed-port: 7890"
    echo "mode: rule"
    echo "proxies:"
    if has_proto hy2; then names="$names, Hysteria2"; cat <<EOF
  - {name: Hysteria2, type: hysteria2, server: $ip, port: $PORT_HY2, password: "$PASSWORD", sni: $CERT_SNI, skip-cert-verify: $SKIP_VERIFY, alpn: [h3]}
EOF
    fi
    if has_proto tuic; then names="$names, TUIC"; cat <<EOF
  - {name: TUIC, type: tuic, server: $ip, port: $PORT_TUIC, uuid: $UUID, password: $PASSWORD, sni: $CERT_SNI, skip-cert-verify: $SKIP_VERIFY, congestion-controller: bbr, udp-relay-mode: native, alpn: [h3]}
EOF
    fi
    if has_proto vless; then names="$names, VLESS-Reality"; cat <<EOF
  - {name: VLESS-Reality, type: vless, server: $ip, port: $PORT_VLESS, uuid: $UUID, network: tcp, tls: true, udp: true, flow: xtls-rprx-vision, servername: $REALITY_SNI, reality-opts: {public-key: $REALITY_PUBLIC, short-id: "$SHORT_ID"}, client-fingerprint: chrome}
EOF
    fi
    if has_proto vmess; then names="$names, VMess-WS"; cat <<EOF
  - {name: VMess-WS, type: vmess, server: $ip, port: $PORT_VMESS, uuid: $UUID, alterId: 0, cipher: auto, network: ws, ws-opts: {path: $WS_PATH}}
EOF
    fi
    if [ "${ARGO:-0}" = "1" ] && [ -n "${ARGO_DOMAIN:-}" ] && has_proto vmess; then names="$names, Argo隧道"; cat <<EOF
  - {name: Argo隧道, type: vmess, server: $ARGO_DOMAIN, port: 443, uuid: $UUID, alterId: 0, cipher: auto, tls: true, servername: $ARGO_DOMAIN, network: ws, ws-opts: {path: $WS_PATH, headers: {Host: $ARGO_DOMAIN}}}
EOF
    fi
    if has_proto anytls; then names="$names, AnyTLS"; cat <<EOF
  - {name: AnyTLS, type: anytls, server: $ip, port: $PORT_ANYTLS, password: $PASSWORD, sni: $CERT_SNI, skip-cert-verify: $SKIP_VERIFY}
EOF
    fi
    if has_proto ss; then names="$names, Shadowsocks2022"; cat <<EOF
  - {name: Shadowsocks2022, type: ss, server: $ip, port: $PORT_SS, cipher: 2022-blake3-aes-128-gcm, password: "$SS_PASSWORD", udp: true}
EOF
    fi
    if has_proto naive; then names="$names, Naive"; cat <<EOF
  - {name: Naive, type: naive, server: $DOMAIN, port: $PORT_NAIVE, username: xiaocha, password: $PASSWORD, sni: $DOMAIN, network: tcp}
  - {name: Naive-H3, type: naive, server: $DOMAIN, port: $PORT_NAIVE, username: xiaocha, password: $PASSWORD, sni: $DOMAIN, network: udp}
EOF
      names="$names, Naive-H3"
    fi
    if has_proto sudoku; then names="$names, SudokuV2"; cat <<EOF
  - name: SudokuV2
    type: sudoku
    server: $ip
    port: $PORT_SUDOKU
    key: "$SUDOKU_CLIENT_KEY"
    server-key: "$SUDOKU_SERVER_PUB"
EOF
    fi
    echo "proxy-groups:"
    echo "  - {name: 小茶, type: select, proxies: [${names#, }]}"
    echo "rules:"
    echo "  - MATCH,小茶"
  } > "$CLIENT_YAML"
  chmod 600 "$CLIENT_YAML"
}

gen_links() {
  local ip="$1" insecure=0
  [ "$SKIP_VERIFY" = "true" ] && insecure=1
  : > "$LINKS_FILE"
  if has_proto hy2; then
    echo "hysteria2://$PASSWORD@$ip:$PORT_HY2?sni=$CERT_SNI&insecure=$insecure&alpn=h3#Hysteria2" >> "$LINKS_FILE"
  fi
  if has_proto tuic; then
    echo "tuic://$UUID:$PASSWORD@$ip:$PORT_TUIC?sni=$CERT_SNI&congestion_control=bbr&udp_relay_mode=native&allow_insecure=$insecure&alpn=h3#TUIC" >> "$LINKS_FILE"
  fi
  if has_proto vless; then
    echo "vless://$UUID@$ip:$PORT_VLESS?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$REALITY_SNI&fp=chrome&pbk=$REALITY_PUBLIC&sid=$SHORT_ID&type=tcp#VLESS-Reality" >> "$LINKS_FILE"
  fi
  if has_proto vmess; then
    local vmess_json="{\"v\":\"2\",\"ps\":\"VMess-WS\",\"add\":\"$ip\",\"port\":\"$PORT_VMESS\",\"id\":\"$UUID\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"\",\"path\":\"$WS_PATH\",\"tls\":\"\"}"
    echo "vmess://$(b64 "$vmess_json")" >> "$LINKS_FILE"
    if [ "${ARGO:-0}" = "1" ] && [ -n "${ARGO_DOMAIN:-}" ]; then
      vmess_json="{\"v\":\"2\",\"ps\":\"Argo隧道\",\"add\":\"$ARGO_DOMAIN\",\"port\":\"443\",\"id\":\"$UUID\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"$ARGO_DOMAIN\",\"path\":\"$WS_PATH\",\"tls\":\"tls\",\"sni\":\"$ARGO_DOMAIN\"}"
      echo "vmess://$(b64 "$vmess_json")" >> "$LINKS_FILE"
    fi
  fi
  if has_proto anytls; then
    echo "anytls://$PASSWORD@$ip:$PORT_ANYTLS?sni=$CERT_SNI&insecure=$insecure#AnyTLS" >> "$LINKS_FILE"
  fi
  if has_proto ss; then
    echo "ss://$(b64 "2022-blake3-aes-128-gcm:$SS_PASSWORD")@$ip:$PORT_SS#Shadowsocks2022" >> "$LINKS_FILE"
  fi
  # Naive / Sudoku v2 无通用分享链接标准, 只在 client.yaml 中提供, 不编造链接格式
  chmod 600 "$LINKS_FILE"
}

setup_sub() {
  # HTTP 订阅服务: 随机端口 + UUID 路径, 文件为聚合订阅 txt 与 Clash YAML
  [ -n "${SUB_TOKEN:-}" ] || SUB_TOKEN=$(gen_uuid)
  [ -n "${SUB_PORT:-}" ] || SUB_PORT=$(rand_port)
  mkdir -p "$SUB_ROOT/$SUB_TOKEN"
  b64 "$(cat "$LINKS_FILE")" > "$SUB_ROOT/$SUB_TOKEN/xcsub.txt"
  cp "$CLIENT_YAML" "$SUB_ROOT/$SUB_TOKEN/clash.yaml"
  chmod -R 700 "$SUB_ROOT"
  save_state
  cat > "/etc/systemd/system/$SUB_SERVICE.service" <<EOF
[Unit]
Description=XiaoCha subscription server
After=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 -m http.server $SUB_PORT --directory $SUB_ROOT --bind 0.0.0.0
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable "$SUB_SERVICE" >/dev/null 2>&1
  systemctl restart "$SUB_SERVICE" >/dev/null 2>&1 || true
}

show_nodes() {
  load_state
  [ -f "$STATE_FILE" ] || die "尚未安装, 先运行安装"
  # 证书状态推导
  CERT_SNI="$CERT_CN"; SKIP_VERIFY="true"
  if [ -n "${DOMAIN:-}" ]; then CERT_SNI="$DOMAIN"; SKIP_VERIFY="false"; fi
  local ip; ip=$(public_ip)
  gen_client_yaml "$ip"; gen_links "$ip"; setup_sub
  echo "=================================================="
  green "小茶八合一 节点信息 (服务器: $ip)"
  echo "=================================================="
  info "【分享链接】(Naive / Sudoku v2 无通用链接格式, 见下方 YAML)"
  cat "$LINKS_FILE"
  echo
  info "【订阅链接】(粘贴到客户端订阅栏, 自动更新)"
  green "聚合订阅: http://$ip:$SUB_PORT/$SUB_TOKEN/xcsub.txt"
  green "Clash订阅: http://$ip:$SUB_PORT/$SUB_TOKEN/clash.yaml"
  echo
  info "【聚合订阅 base64】(复制整段导入支持订阅的客户端)"
  b64 "$(cat "$LINKS_FILE")"; echo
  echo
  info "【Clash/Mihomo 客户端配置】已保存: $CLIENT_YAML"
  info "  含全部协议 (含 Naive / Sudoku v2), 内核需 >= v1.19.36"
  echo
  yellow "提醒: 以上链接含全部凭证, 不要外传; 云厂商安全组需放行对应端口 (见菜单-防火墙)。"
}

# ---------- 服务 ----------
write_service() {
  cat > "/etc/systemd/system/$SERVICE.service" <<EOF
[Unit]
Description=XiaoCha 8-in-1 proxy (Mihomo core)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=$CORE_BIN -d $BASE_DIR -f $SERVER_YAML
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable "$SERVICE" >/dev/null 2>&1
}

apply_config() {
  gen_server_yaml
  if ! "$CORE_BIN" -t -d "$BASE_DIR" -f "$SERVER_YAML" >/dev/null 2>&1; then
    "$CORE_BIN" -t -d "$BASE_DIR" -f "$SERVER_YAML"
    die "配置校验失败, 已中止 (服务未重启)"
  fi
  write_service
  systemctl restart "$SERVICE"
  sleep 1
  systemctl is-active --quiet "$SERVICE" || { journalctl -u "$SERVICE" -n 20 --no-pager; die "服务启动失败, 见上方日志"; }
}

# ---------- Argo 临时隧道 ----------
setup_argo() {
  local arch url
  arch=$(detect_arch)
  if [ ! -x "$BIN_DIR/cloudflared" ]; then
    url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${arch}"
    info "下载 cloudflared ..."
    curl -fL --retry 3 -o "$BIN_DIR/cloudflared" "$url" || { yellow "cloudflared 下载失败, 跳过 Argo"; ARGO=0; return; }
    chmod +x "$BIN_DIR/cloudflared"
  fi
  cat > "/etc/systemd/system/$ARGO_SERVICE.service" <<EOF
[Unit]
Description=XiaoCha Argo quick tunnel
After=network-online.target $SERVICE.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=$BIN_DIR/cloudflared tunnel --no-autoupdate --url http://127.0.0.1:$PORT_VMESS
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable "$ARGO_SERVICE" >/dev/null 2>&1
  systemctl restart "$ARGO_SERVICE"
  info "等待 Argo 临时域名分配 (最多 30 秒)..."
  local i
  for i in $(seq 1 15); do
    sleep 2
    ARGO_DOMAIN=$(journalctl -u "$ARGO_SERVICE" -n 50 --no-pager 2>/dev/null \
      | grep -oE '[a-z0-9-]+\.trycloudflare\.com' | tail -1)
    [ -n "$ARGO_DOMAIN" ] && break
  done
  if [ -n "$ARGO_DOMAIN" ]; then green "Argo 临时域名: $ARGO_DOMAIN";
  else yellow "Argo 域名暂未获取, 稍后在菜单里查看节点会自动刷新"; fi
}

refresh_argo_domain() {
  [ "${ARGO:-0}" = "1" ] || return 0
  local d
  d=$(journalctl -u "$ARGO_SERVICE" -n 100 --no-pager 2>/dev/null \
    | grep -oE '[a-z0-9-]+\.trycloudflare\.com' | tail -1)
  if [ -n "$d" ] && [ "$d" != "${ARGO_DOMAIN:-}" ]; then
    ARGO_DOMAIN="$d"; save_state
  fi
}

# ---------- 防火墙 (只提示/可选, 不擅自关闭) ----------
firewall_hint() {
  load_state
  echo "需要放行的端口 (云厂商安全组 + 系统防火墙):"
  has_proto hy2    && echo "  UDP $PORT_HY2  Hysteria2"
  has_proto tuic   && echo "  UDP $PORT_TUIC  TUIC"
  has_proto vless  && echo "  TCP $PORT_VLESS  VLESS-Reality"
  has_proto vmess  && echo "  TCP $PORT_VMESS  VMess-WS"
  has_proto anytls && echo "  TCP $PORT_ANYTLS  AnyTLS"
  has_proto ss     && echo "  TCP+UDP $PORT_SS  Shadowsocks-2022"
  has_proto naive  && echo "  TCP+UDP $PORT_NAIVE  NaiveProxy"
  has_proto sudoku && echo "  TCP+UDP $PORT_SUDOKU  Sudoku v2"
  [ -n "${SUB_PORT:-}" ] && echo "  TCP $SUB_PORT  订阅服务"
  echo "Argo 隧道不需要放行端口 (出站连接)。"
}

firewall_open() {
  load_state
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    has_proto hy2    && ufw allow "$PORT_HY2/udp" >/dev/null
    has_proto tuic   && ufw allow "$PORT_TUIC/udp" >/dev/null
    has_proto vless  && ufw allow "$PORT_VLESS/tcp" >/dev/null
    has_proto vmess  && ufw allow "$PORT_VMESS/tcp" >/dev/null
    has_proto anytls && ufw allow "$PORT_ANYTLS/tcp" >/dev/null
    has_proto ss     && { ufw allow "$PORT_SS/tcp" >/dev/null; ufw allow "$PORT_SS/udp" >/dev/null; }
    has_proto naive  && { ufw allow "$PORT_NAIVE/tcp" >/dev/null; ufw allow "$PORT_NAIVE/udp" >/dev/null; }
    has_proto sudoku && { ufw allow "$PORT_SUDOKU/tcp" >/dev/null; ufw allow "$PORT_SUDOKU/udp" >/dev/null; }
    green "ufw 已放行上述端口 (云厂商安全组仍需手动放行)"
  elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    has_proto hy2    && firewall-cmd --permanent --add-port="$PORT_HY2/udp" >/dev/null
    has_proto tuic   && firewall-cmd --permanent --add-port="$PORT_TUIC/udp" >/dev/null
    has_proto vless  && firewall-cmd --permanent --add-port="$PORT_VLESS/tcp" >/dev/null
    has_proto vmess  && firewall-cmd --permanent --add-port="$PORT_VMESS/tcp" >/dev/null
    has_proto anytls && firewall-cmd --permanent --add-port="$PORT_ANYTLS/tcp" >/dev/null
    has_proto ss     && { firewall-cmd --permanent --add-port="$PORT_SS/tcp" >/dev/null; firewall-cmd --permanent --add-port="$PORT_SS/udp" >/dev/null; }
    has_proto naive  && { firewall-cmd --permanent --add-port="$PORT_NAIVE/tcp" >/dev/null; firewall-cmd --permanent --add-port="$PORT_NAIVE/udp" >/dev/null; }
    has_proto sudoku && { firewall-cmd --permanent --add-port="$PORT_SUDOKU/tcp" >/dev/null; firewall-cmd --permanent --add-port="$PORT_SUDOKU/udp" >/dev/null; }
    firewall-cmd --reload >/dev/null
    green "firewalld 已放行上述端口 (云厂商安全组仍需手动放行)"
  else
    yellow "未检测到启用的 ufw/firewalld, 系统防火墙无需处理; 别忘了云厂商安全组。"
  fi
}

# ---------- 安装 ----------
do_install() {
  need_root
  install_deps
  # 协议选择: 环境变量 XC_PROTOCOLS 逗号分隔, 默认全开 (naive 无域名自动跳过)
  PROTOCOLS="${XC_PROTOCOLS:-hy2,tuic,vless,vmess,anytls,ss,naive,sudoku}"
  DOMAIN="${XC_DOMAIN:-}"
  ARGO="${XC_ARGO:-0}"
  if [ -t 0 ] && [ -z "${XC_NONINTERACTIVE:-}" ]; then
    echo "小茶八合一 v$XC_VERSION — 回车即默认安装 (8 协议全开)"
    printf '域名 (可选, Naive 需要; 没有直接回车跳过 Naive): '
    read -r input_domain || true
    [ -n "${input_domain:-}" ] && DOMAIN="$input_domain"
    printf '开启 Argo 临时隧道? IP 被墙时保底 [y/N]: '
    read -r input_argo || true
    case "${input_argo:-}" in y|Y) ARGO=1;; esac
  fi
  mkdir -p "$BASE_DIR"; chmod 700 "$BASE_DIR"
  download_core
  gen_secrets
  gen_ports
  setup_cert
  if has_proto naive && [ -z "${DOMAIN:-}" ]; then
    yellow "未提供域名/正规证书, 跳过 NaiveProxy (其余 7 协议照常)"
    PROTOCOLS=$(echo "$PROTOCOLS" | sed 's/naive,//; s/,naive//; s/^naive$//')
  fi
  ARGO_DOMAIN=""
  save_state
  apply_config
  [ "$ARGO" = "1" ] && { setup_argo; save_state; }
  # 安装菜单命令 xc (curl 管道运行时 $0 不是真实文件, 从 GitHub 拉一份装到 /usr/local/bin/xc)
  if [ -f "$0" ] && head -1 "$0" 2>/dev/null | grep -q '^#!'; then
    install -m 755 "$0" "$BIN_DIR/xc" 2>/dev/null || true
  fi
  if [ ! -s "$BIN_DIR/xc" ]; then
    curl -fsSL "https://raw.githubusercontent.com/salvager2019/xiaocha-sbx/main/xiaocha.sh" -o "$BIN_DIR/xc" 2>/dev/null && chmod 755 "$BIN_DIR/xc" || true
  fi
  green "安装完成! 以后输入 xc 打开管理菜单。"
  firewall_hint
  echo
  show_nodes
}

do_uninstall() {
  need_root
  printf '确认卸载小茶八合一? 将删除服务与全部配置凭证 [y/N]: '
  read -r ans || true
  case "${ans:-}" in y|Y) ;; *) echo "已取消"; return;; esac
  systemctl disable --now "$SERVICE" "$ARGO_SERVICE" "$SUB_SERVICE" >/dev/null 2>&1
  rm -f "/etc/systemd/system/$SERVICE.service" "/etc/systemd/system/$ARGO_SERVICE.service" "/etc/systemd/system/$SUB_SERVICE.service"
  systemctl daemon-reload
  rm -rf "$BASE_DIR"
  rm -f "$BIN_DIR/xc"
  yellow "已卸载。内核 $CORE_BIN 与 cloudflared 保留, 如需删除: rm $CORE_BIN $BIN_DIR/cloudflared"
}

# ---------- BBR 加速 ----------
bbr_status() {
  echo "当前拥塞控制: $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"
  echo "当前队列算法: $(sysctl -n net.core.default_qdisc 2>/dev/null)"
  echo "内核可用算法: $(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null)"
  echo "内核版本: $(uname -r)"
}
bbr_apply() { # $1=算法名
  local algo="$1"
  modprobe tcp_bbr 2>/dev/null || true
  if ! sysctl -n net.ipv4.tcp_available_congestion_control | grep -qw "$algo"; then
    yellow "当前内核不支持 $algo (可用: $(sysctl -n net.ipv4.tcp_available_congestion_control))"
    return 1
  fi
  cat > /etc/sysctl.d/99-xiaocha-bbr.conf <<EOF
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=$algo
net.ipv4.tcp_fastopen=3
EOF
  sysctl --system >/dev/null 2>&1
  if [ "$(sysctl -n net.ipv4.tcp_congestion_control)" = "$algo" ]; then
    green "已开启 $algo + fq 加速 (重启后仍生效)"
  else
    yellow "设置未生效, 当前: $(sysctl -n net.ipv4.tcp_congestion_control)"
  fi
}
bbr_menu() {
  while :; do
    echo
    echo "----- BBR 加速 -----"
    bbr_status
    echo " 1) 开启 BBR (推荐, 内核 4.9+)"
    echo " 2) 开启 BBR2 (需内核支持, 不支持会提示)"
    echo " 3) 关闭加速 (恢复 cubic)"
    echo " 0) 返回"
    printf '请选择: '; read -r c || return
    case "$c" in
      1) bbr_apply bbr ;;
      2) bbr_apply bbr2 ;;
      3) rm -f /etc/sysctl.d/99-xiaocha-bbr.conf
         sysctl -w net.ipv4.tcp_congestion_control=cubic >/dev/null 2>&1
         sysctl -w net.core.default_qdisc=fq_codel >/dev/null 2>&1
         green "已恢复 cubic" ;;
      0) return ;;
      *) yellow "无效选择" ;;
    esac
  done
}

# ---------- 协议管理 (删除/恢复/单改端口, v1.3.0 新增) ----------
ALL_PROTOS="hy2 tuic vless vmess anytls ss naive sudoku"
proto_name() {
  case "$1" in
    hy2) echo "Hysteria2";; tuic) echo "TUIC";; vless) echo "VLESS-Reality";;
    vmess) echo "VMess-WS";; anytls) echo "AnyTLS";; ss) echo "Shadowsocks2022";;
    naive) echo "NaiveProxy";; sudoku) echo "Sudoku v2";; *) echo "$1";;
  esac
}
proto_port_var() {
  case "$1" in
    hy2) echo PORT_HY2;; tuic) echo PORT_TUIC;; vless) echo PORT_VLESS;;
    vmess) echo PORT_VMESS;; anytls) echo PORT_ANYTLS;; ss) echo PORT_SS;;
    naive) echo PORT_NAIVE;; sudoku) echo PORT_SUDOKU;;
  esac
}
proto_port() { local v; v=$(proto_port_var "$1"); echo "${!v:-}"; }
set_proto_port() { local v; v=$(proto_port_var "$1"); printf -v "$v" '%s' "$2"; }
proto_count() { local n=0 p; for p in $ALL_PROTOS; do has_proto "$p" && n=$((n+1)); done; echo "$n"; }
remove_proto() { # 从 PROTOCOLS 移除 (端口/凭证保留在 state, 恢复时原样回来)
  local out="" p
  for p in $ALL_PROTOS; do
    [ "$p" = "$1" ] && continue
    has_proto "$p" && out="${out:+$out,}$p"
  done
  PROTOCOLS="$out"
}
add_proto() { # 按固定顺序插回
  local out="" p
  for p in $ALL_PROTOS; do
    if [ "$p" = "$1" ] || has_proto "$p"; then out="${out:+$out,}$p"; fi
  done
  PROTOCOLS="$out"
}
# 软应用: 校验失败返回 1 不退出, 供协议管理回滚用 (原 apply_config 行为不变)
apply_config_soft() {
  gen_server_yaml
  "$CORE_BIN" -t -d "$BASE_DIR" -f "$SERVER_YAML" >/dev/null 2>&1 || return 1
  write_service
  systemctl restart "$SERVICE" >/dev/null 2>&1
  sleep 1
  systemctl is-active --quiet "$SERVICE"
}
# 快照/回滚: 协议列表 + 全部端口 + Argo 状态
snapshot_state() {
  SNAP_PROTOCOLS="$PROTOCOLS"; SNAP_ARGO="${ARGO:-0}"; SNAP_ARGO_DOMAIN="${ARGO_DOMAIN:-}"
  local p; for p in $ALL_PROTOS; do printf -v "SNAP_PORT_$p" '%s' "$(proto_port "$p")"; done
}
rollback_state() {
  PROTOCOLS="$SNAP_PROTOCOLS"; ARGO="$SNAP_ARGO"; ARGO_DOMAIN="$SNAP_ARGO_DOMAIN"
  local p v; for p in $ALL_PROTOS; do v="SNAP_PORT_$p"; set_proto_port "$p" "${!v}"; done
  save_state; gen_server_yaml
  systemctl restart "$SERVICE" >/dev/null 2>&1 || true
  [ "${ARGO:-0}" = "1" ] && setup_argo >/dev/null 2>&1
  save_state
}
list_protos() { # $1=all 显示全部含未启用; 否则只显示已启用
  local i=0 p mark
  for p in $ALL_PROTOS; do
    i=$((i+1))
    if has_proto "$p"; then mark="已启用"
    elif [ "${1:-}" = "all" ]; then mark="未启用"
    else continue; fi
    printf ' %d) %-16s %s  端口 %s\n' "$i" "$(proto_name "$p")" "$mark" "$(proto_port "$p")"
  done
}
pick_proto() { # $1=all|enabled; 结果写入 PICKED, 取消返回 1
  local n i=0 p
  printf '请选择协议编号 (0 返回): '; read -r n || return 1
  case "$n" in ''|*[!0-9]*) yellow "无效选择"; return 1;; esac
  [ "$n" = "0" ] && return 1
  for p in $ALL_PROTOS; do
    i=$((i+1))
    if [ "$i" = "$n" ]; then
      if [ "${1:-}" != "all" ] && ! has_proto "$p"; then yellow "$(proto_name "$p") 未启用"; return 1; fi
      PICKED="$p"; return 0
    fi
  done
  yellow "无效选择"; return 1
}
proto_manage_menu() {
  load_state
  [ -f "$STATE_FILE" ] || { yellow "尚未安装, 先运行安装"; return; }
  while :; do
    echo
    echo "----- 协议管理 (删除 / 恢复) -----"
    echo "删除只是停用: 端口和凭证保留, 随时可恢复, 订阅里自动移除/加回。"
    list_protos all
    pick_proto all || return
    local p="$PICKED" name; name=$(proto_name "$p")
    if has_proto "$p"; then
      if [ "$(proto_count)" -le 1 ]; then yellow "只剩最后一个协议, 不能再删 (要全停请用卸载)"; continue; fi
      printf '确认删除 %s? 客户端订阅更新后该节点消失 [y/N]: ' "$name"
      read -r ans || continue
      case "${ans:-}" in y|Y) ;; *) echo "已取消"; continue;; esac
      snapshot_state
      remove_proto "$p"
      if [ "$p" = "vmess" ] && [ "${ARGO:-0}" = "1" ]; then
        yellow "Argo 隧道依赖 VMess-WS, 一并关闭 Argo"
        ARGO=0; ARGO_DOMAIN=""
        systemctl disable --now "$ARGO_SERVICE" >/dev/null 2>&1
      fi
      save_state
      if apply_config_soft; then green "$name 已删除"; show_nodes
      else red "配置校验/启动失败, 已回滚到删除前状态"; rollback_state; fi
    else
      if [ "$p" = "naive" ] && [ -z "${DOMAIN:-}" ]; then
        yellow "NaiveProxy 需要真域名+正规证书, 当前未配置域名, 不能恢复 (重装时填域名启用)"
        continue
      fi
      printf '恢复 %s (端口 %s)? [y/N]: ' "$name" "$(proto_port "$p")"
      read -r ans || continue
      case "${ans:-}" in y|Y) ;; *) echo "已取消"; continue;; esac
      snapshot_state
      add_proto "$p"; save_state
      if apply_config_soft; then green "$name 已恢复"; show_nodes
      else red "配置校验/启动失败, 已回滚到恢复前状态"; rollback_state; fi
    fi
    load_state
  done
}
valid_new_port() { # $1=协议 $2=新端口; 校验范围/冲突/系统占用
  local p="$1" port="$2" q
  case "$port" in ''|*[!0-9]*) yellow "端口必须是数字"; return 1;; esac
  if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then yellow "端口范围 1-65535"; return 1; fi
  if [ "$port" = "$(proto_port "$p")" ]; then yellow "与当前端口相同, 无需修改"; return 1; fi
  for q in $ALL_PROTOS; do
    if [ "$q" != "$p" ] && has_proto "$q" && [ "$port" = "$(proto_port "$q")" ]; then
      yellow "端口 $port 已被 $(proto_name "$q") 占用"; return 1
    fi
  done
  if [ -n "${SUB_PORT:-}" ] && [ "$port" = "$SUB_PORT" ]; then
    yellow "端口 $port 是订阅服务端口, 不能占用"; return 1
  fi
  if ss -tuln 2>/dev/null | grep -q ":$port "; then
    yellow "端口 $port 已被本机其他程序占用"; return 1
  fi
  return 0
}
proto_port_menu() {
  load_state
  [ -f "$STATE_FILE" ] || { yellow "尚未安装, 先运行安装"; return; }
  while :; do
    echo
    echo "----- 修改单个协议端口 -----"
    echo "改完配置/订阅/分享链接自动更新; 云厂商安全组记得放行新端口。"
    list_protos
    pick_proto enabled || return
    local p="$PICKED" name old newport
    name=$(proto_name "$p"); old=$(proto_port "$p")
    printf '%s 当前端口 %s, 输入新端口 (回车取消): ' "$name" "$old"
    read -r newport || continue
    [ -n "${newport:-}" ] || { echo "已取消"; continue; }
    valid_new_port "$p" "$newport" || continue
    snapshot_state
    set_proto_port "$p" "$newport"; save_state
    if apply_config_soft; then
      # VMess 端口变了, Argo 隧道目标端口要同步
      if [ "$p" = "vmess" ] && [ "${ARGO:-0}" = "1" ]; then setup_argo; save_state; fi
      green "$name 端口已改: $old -> $newport"
      show_nodes
    else
      red "配置校验/启动失败, 已回滚到修改前状态"; rollback_state
    fi
    load_state
  done
}

# ---------- 菜单 ----------
menu() {
  need_root
  while :; do
    echo
    echo "========== 小茶八合一 v$XC_VERSION =========="
    if [ -f "$STATE_FILE" ]; then
      load_state
      echo "状态: $(systemctl is-active "$SERVICE" 2>/dev/null)  协议: $PROTOCOLS"
    else
      echo "状态: 未安装"
    fi
    echo " 1) 安装 / 重装 (重新生成全部凭证)"
    echo " 2) 查看节点 (分享链接 + 订阅 + YAML)"
    echo " 3) 更换全部端口"
    echo " 4) 更换 UUID 与密码"
    echo " 5) 更新内核"
    echo " 6) 重启服务"
    echo " 7) 查看运行日志"
    echo " 8) 防火墙端口 (查看 / 放行)"
    echo " 9) Argo 临时隧道 开/关"
    echo "10) BBR 加速 (开启/关闭/查看)"
    echo "11) 卸载"
    echo "12) 协议管理 (删除 / 恢复某个协议)"
    echo "13) 修改单个协议端口"
    echo " 0) 退出"
    printf '请选择: '
    read -r choice || exit 0
    case "$choice" in
      1) do_install ;;
      2) load_state; refresh_argo_domain; show_nodes ;;
      3) load_state; gen_ports; save_state; apply_config
         [ "${ARGO:-0}" = "1" ] && setup_argo && save_state
         green "端口已更换"; show_nodes ;;
      4) load_state; gen_secrets; save_state; apply_config
         green "UUID 与密码已更换 (旧节点全部失效)"; show_nodes ;;
      5) download_core; systemctl restart "$SERVICE"; green "内核已更新: $($CORE_BIN -v | head -1)" ;;
      6) systemctl restart "$SERVICE"; [ "${ARGO:-0}" = "1" ] && systemctl restart "$ARGO_SERVICE"
         green "已重启" ;;
      7) journalctl -u "$SERVICE" -n 50 --no-pager ;;
      8) firewall_hint; printf '现在放行系统防火墙端口? [y/N]: '; read -r a || true
         case "${a:-}" in y|Y) firewall_open;; esac ;;
      9) load_state
         if [ "${ARGO:-0}" = "1" ]; then
           ARGO=0; ARGO_DOMAIN=""; systemctl disable --now "$ARGO_SERVICE" >/dev/null 2>&1
           save_state; green "Argo 已关闭"
         else
           ARGO=1; setup_argo; save_state; show_nodes
         fi ;;
      10) bbr_menu ;;
      11) do_uninstall ;;
      12) proto_manage_menu ;;
      13) proto_port_menu ;;
      0) exit 0 ;;
      *) yellow "无效选择" ;;
    esac
  done
}

case "${1:-menu}" in
  install) do_install ;;
  nodes)   load_state; refresh_argo_domain; show_nodes ;;
  uninstall) do_uninstall ;;
  bbr)       bbr_menu ;;
  menu)    menu ;;
  *) echo "用法: bash xiaocha.sh [install|nodes|uninstall|menu]"; exit 1 ;;
esac
