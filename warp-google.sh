#!/usr/bin/env bash
# WARP Google IPv4 1.2.0 — 支持 bash <(curl -fsSL URL) 和本地运行
# 只有收到完整的结束标记后才会调用主程序，交互输入仍来自终端。
warp_google_launch() (
    umask 077
    local script
    script=$(mktemp /tmp/warp-google.XXXXXXXX) || exit 1
    trap 'rm -f -- "$script"' EXIT
    cat > "$script" <<'WARP_GOOGLE_PAYLOAD_120' || exit 1
#!/usr/bin/env bash
# WARP Google IPv4 1.2.0 — 基于 VPS值得买 https://vpszdm.com/warp-google.sh 1.1.0 修改
# 保留原安装源和 IPv4 列表。仅支持宿主机 OUTPUT TCP，不能覆盖 UDP、IPv6 或容器转发。
set -o pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C
bin=/usr/local/bin/warp
helper=/usr/local/bin/warp-google
backup=/usr/local/bin/warp.before-v4-upgrade
unit=/etc/systemd/system/warp-google.service
conf=/etc/warp-google-redsocks.conf
proxy=socks5://127.0.0.1:40000
info() { echo "[INFO] $*"; }
ok() { echo "[OK] $*"; }
warn() { echo "[WARN] $*" >&2; }
die() { warn "$*"; exit 1; }
hr() { echo '-----------------------------------------------'; }
confirm() { local ans; read -r -p "$1 [y/N] " ans && [[ $ans =~ ^[Yy]$ ]]; }
cli() { warp-cli --accept-tos "$@"; }

trace4() {
    local trace
    trace=$(curl -q -4 -fsS --max-time 10 --noproxy '' -x "$proxy" https://www.cloudflare.com/cdn-cgi/trace) || return 1
    grep -Eq '^warp=(on|plus)[[:space:]]*$' <<< "$trace" || return 1
    awk -F= '$1=="ip" && $2 ~ /^[0-9.]+$/ {print $2;found=1} END {exit !found}' <<< "$trace"
}
show_ip() {
    local addr
    addr=$(curl -q -4 -fsS --noproxy '*' --max-time 8 https://api.ipify.org) || addr=未知
    echo "本机默认 IPv4：$addr"
    addr=$(trace4) || addr=未确认
    echo "WARP IPv4（Cloudflare Trace）：$addr"
    addr=$(curl -q -fsS --noproxy '' -x socks5h://127.0.0.1:40000 --max-time 8 https://api6.ipify.org) || addr=不可用
    echo "WARP IPv6：$addr"
}
probe() {
    local label=$1 response code url
    shift
    response=$(curl -q -4 -sS --max-time 12 "$@" -o /dev/null -w '%{http_code}|%{redirect_url}' https://www.google.com/) || { warn "$label 连接失败"; return 3; }
    code=${response%%|*}
    url=${response#*|}
    echo "$label HTTP $code ${url%%\?*}"
    case "$url" in
        *hkredirect*|*google.com.hk*|*google.cn*) warn '检测到地区跳转'; return 1 ;;
        */sorry/*) warn '检测到人机验证'; return 2 ;;
    esac
    case "$code" in
        200) return 0 ;;
        429) warn '请求受限'; return 2 ;;
        *) warn '未通过 HTTP 200 检查，无法判断地区'; return 3 ;;
    esac
}
check_google() {
    local addr a b
    addr=$(trace4) || { warn '无法通过 Cloudflare Trace 确认 WARP IPv4，请检查 40000 端口'; return 3; }
    echo "WARP IPv4（Trace）：$addr"
    probe 'WARP IPv4' --noproxy '' -x "$proxy"; a=$?
    probe '本机 IPv4（现有分流）' --noproxy '*'; b=$?
    iptables -t nat -C OUTPUT -j WARP_GOOGLE 2>/dev/null || { warn '未找到 OUTPUT 分流入口'; return 3; }
    if (( a == 0 && b != 0 )); then
        warn '仅本机路径异常，请检查分流规则及 redsocks。'
        return 3
    fi
    (( a == 0 )) || return "$a"
    ok '两个 IPv4 请求均返回 HTTP 200'
}
connect_proxy() {
    local n
    cli mode proxy && cli proxy port 40000 && cli connect || return 1
    for ((n=0;n<20;n++)); do
        if cli status 2>/dev/null | grep -qw Connected; then sleep 2; return 0; fi
        sleep 1
    done
    return 1
}
refresh() {
    local max=${1:-10} i rc
    [[ $max =~ ^([1-9]|[1-9][0-9]|100)$ ]] || { warn '尝试次数须为 1 至 100'; return 1; }
    check_google; rc=$?
    (( rc != 0 )) || { info '当前检测通过，无需刷新'; return 0; }
    (( rc != 3 )) || return 3
    warn '刷新会断开 WARP 并删除、重建设备注册。付费或组织账户请勿使用。'
    confirm "确认最多重新注册 $max 次？" || return 1
    for ((i=1;i<=max;i++)); do
        info "刷新 $i/$max"
        cli disconnect || return 3
        if ! cli registration delete && ! cli delete; then
            warn '无法删除注册，尝试恢复连接'
            cli connect
            return 3
        fi
        cli registration new || cli register || { warn '重新注册失败，WARP 已断开，请检查 warp-cli registration new'; return 3; }
        connect_proxy || { warn '恢复代理失败，检查 warp-cli status'; return 3; }
        check_google; rc=$?
        (( rc == 0 )) && return 0
        (( rc == 3 )) && return 3
        (( i == max )) || sleep 3
    done
    warn '未获得通过检测的出口，已保留最后一次连接。'
    return 1
}

# 同目录临时文件，校验后原子替换。由入口将完整脚本写入临时文件。
save_command() (
    [[ -f $1 ]] || die "请将脚本保存为普通文件后执行"
    local tmp
    tmp=$(mktemp "$bin.tmp.XXXXXXXX") || exit 1
    trap 'rm -f -- "$tmp"' EXIT
    cp -- "$1" "$tmp" && bash -n "$tmp" && chmod 755 "$tmp" && mv -fT "$tmp" "$bin"
)
upgrade() {
    [[ -f $bin && ! -L $bin && -x $helper ]] || die '未找到原版 warp 和 warp-google，请先检查安装状态'
    grep -q 'WARP_GOOGLE\|/usr/local/bin/warp-google' "$bin" || die '无法识别原管理命令，停止覆盖'
    if cmp -s "$src" "$bin"; then ok '已是当前版本'; return; fi
    [[ ! -e $backup && ! -L $backup ]] || die "已有备份 $backup，请先保留到其他位置"
    cp -p "$bin" "$backup" || die '备份失败'
    save_command "$src" || die '升级失败'
    ok "已更新 $bin，备份为 $backup。运行 warp test 检查。"
}
rollback() {
    [[ -f $backup && ! -L $backup && -f $bin && ! -L $bin ]] || die '缺少备份或当前命令'
    grep -q '^# WARP Google IPv4 1.2.0' "$bin" || die '当前命令已变更'
    bash -n "$backup" && mv -fT "$backup" "$bin" || die '回滚失败'
    ok '已恢复原管理命令，不改变 WARP 注册和连接'
}
install_warp() {
    hr
    info "安装 Cloudflare WARP 官方客户端..."

    if command -v warp-cli &>/dev/null; then
        ok "warp-cli 已安装，跳过"
        return 0
    fi

    case $OS in
        ubuntu|debian)
            apt-get update -qq
            apt-get install -y -qq gnupg curl wget lsb-release
            curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg \
                | gpg --yes --dearmor --output /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg || die "软件源密钥导入失败"
            echo "deb [arch=${DPKG_ARCH} signed-by=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg] https://pkg.cloudflareclient.com/ ${CODENAME} main" \
                > /etc/apt/sources.list.d/cloudflare-client.list
            apt-get update -qq
            apt-get install -y cloudflare-warp
            ;;
        centos|rhel|rocky|almalinux|fedora)
            cat > /etc/yum.repos.d/cloudflare-warp.repo <<'EOF'
[cloudflare-warp]
name=Cloudflare WARP
baseurl=https://pkg.cloudflareclient.com/rpm
enabled=1
gpgcheck=1
gpgkey=https://pkg.cloudflareclient.com/pubkey.gpg
EOF
            if command -v dnf &>/dev/null; then
                dnf install -y cloudflare-warp
            else
                yum install -y cloudflare-warp
            fi
            ;;
        *)
            die "不支持的操作系统: ${OS}（支持：Ubuntu / Debian / CentOS / RHEL / Rocky / AlmaLinux / Fedora）"
            ;;
    esac

    command -v warp-cli &>/dev/null || die "WARP 安装失败，请检查网络或手动安装"
    ok "warp-cli 安装完成"
}

install_all() {
    [[ -f /etc/os-release ]] || die '缺少系统信息'
    . /etc/os-release
    OS=$ID
    CODENAME=${VERSION_CODENAME:-}
    DPKG_ARCH=$(dpkg --print-architecture 2>/dev/null || echo amd64)
    local f
    for f in "$bin" "$helper" "$unit" "$conf"; do
        [[ ! -e $f && ! -L $f ]] || die "已存在 $f，旧版请使用 upgrade"
    done
    if command -v warp-cli >/dev/null; then die '检测到独立 WARP 客户端，停止以免修改已有注册'; fi
    confirm '将安装 WARP、接受其服务条款并配置本机指定 IPv4 网段的 TCP 分流，继续？' || return 1
    case "$OS" in
        debian|ubuntu)
            apt-get update && apt-get install -y curl ca-certificates gnupg redsocks iptables || die '依赖安装失败' ;;
        centos|rhel|rocky|almalinux|fedora)
            yum install -y curl ca-certificates redsocks iptables || die '请检查 redsocks 软件源' ;;
        *) die "不支持的系统 $OS" ;;
    esac
    if iptables -t nat -L WARP_GOOGLE -n >/dev/null 2>&1; then die "检测到同名分流链，停止安装"; fi
    install_warp
    systemctl enable --now warp-svc || die '无法启动 warp-svc'
    sleep 2
    cli registration new || cli register || die '注册失败'
    connect_proxy || die 'WARP 代理模式连接失败'
    mkdir -p /usr/local/bin || die '创建目录失败'
    save_command "$src" || die '管理命令安装失败'
    cat > "$conf" <<'EOF' || die '配置写入失败'
base {
    log_debug = off;
    log_info = off;
    log = "stderr";
    daemon = off;
    redirector = iptables;
}
redsocks {
    local_ip = 127.0.0.1;
    local_port = 12346;
    ip = 127.0.0.1;
    port = 40000;
    type = socks5;
}
EOF
    cat > "$helper" <<'SCRIPT' || die '分流脚本写入失败'
#!/usr/bin/env bash
set -e
GOOGLE_IPS="
8.8.4.0/24
8.8.8.0/24
34.0.0.0/9
35.184.0.0/13
35.192.0.0/12
35.224.0.0/12
35.240.0.0/13
64.233.160.0/19
66.102.0.0/20
66.249.64.0/19
72.14.192.0/18
74.125.0.0/16
104.132.0.0/14
108.177.0.0/17
142.250.0.0/15
172.217.0.0/16
172.253.0.0/16
173.194.0.0/16
209.85.128.0/17
216.58.192.0/19
216.239.32.0/19
"
nat() { iptables -w -t nat "$@"; }
stop_rules() {
    if nat -C OUTPUT -j WARP_GOOGLE 2>/dev/null; then nat -D OUTPUT -j WARP_GOOGLE; fi
    if nat -L WARP_GOOGLE -n >/dev/null 2>&1; then
        nat -F WARP_GOOGLE
        nat -X WARP_GOOGLE
    fi
}
case "$1" in
    start)
        stop_rules
        nat -N WARP_GOOGLE
        for net in $GOOGLE_IPS; do
            nat -A WARP_GOOGLE -d "$net" -p tcp -j REDIRECT --to-ports 12346
        done
        nat -A OUTPUT -j WARP_GOOGLE ;;
    stop) stop_rules ;;
    status) nat -L WARP_GOOGLE -nv ;;
    *) exit 1 ;;
esac
SCRIPT
    chmod 755 "$helper" || die '分流脚本权限错误'
    cat > "$unit" <<EOF || die '服务写入失败'
[Unit]
Description=WARP Google IPv4 transparent proxy
After=network.target warp-svc.service
Wants=warp-svc.service

[Service]
Type=simple
ExecStart=$(command -v redsocks) -c $conf
ExecStartPost=$helper start
ExecStopPost=$helper stop
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload && systemctl enable --now warp-google || die '启动失败，请查看 journalctl -u warp-google'
    ok '安装完成，开始检测'
    check_google || { warn '检测未通过，请查看 warp status 和 warp test'; return 1; }
}
uninstall() {
    [[ -f $conf && -f $unit ]] && grep -Fq "$conf" "$unit" || { warn '原版安装请先 rollback，再用原版卸载。'; return 1; }
    confirm '删除本版分流服务、配置和管理命令并断开 WARP？保留软件包及注册。' || return 1
    systemctl disable --now warp-google && "$helper" stop || return 1
    cli disconnect || warn '未能断开 WARP'
    rm -f -- "$unit" "$helper" "$conf" "$bin" && systemctl daemon-reload
}
run() {
    case "$1" in
        install|1) install_all ;;
        uninstall|2) uninstall ;;
        status|3) cli status; "$helper" status ;;
        test|4) check_google ;;
        ip|5) show_ip ;;
        refresh|6) refresh "$2" ;;
        upgrade|7) upgrade ;;
        rollback|8) rollback ;;
        start) cli connect && systemctl restart warp-google ;;
        stop) systemctl stop warp-google && "$helper" stop && cli disconnect ;;
        restart) run stop && run start ;;
        *) echo '用法：warp {install|upgrade|rollback|status|test|ip|refresh [N]|start|stop|restart|uninstall}'; return 1 ;;
    esac
}
main() {
    [[ $EUID == 0 ]] || die '请以 root 运行'
    src=${BASH_SOURCE[0]}
    if [[ $# -gt 0 ]]; then run "$@"; return $?; fi
    local choice count
    while true; do
        hr
        echo 'WARP Google IPv4 1.2.0'
        echo '1 全新安装    2 移除本版分流（保留软件包）'
        echo '3 查看状态    4 双路径检测    5 查看 IP'
        echo '6 刷新出口    7 升级原版管理命令    8 回滚升级'
        echo '0 退出'
        read -rp '选择 [0-8]：' choice || return 0
        case "$choice" in
            0) return 0 ;;
            6) read -rp '最多尝试次数 [10]：' count || return 1; refresh "${count:-10}" ;;
            2|8) run "$choice" && return 0 ;;
            [13457]) run "$choice" ;;
            *) warn '请输入 0 至 8' ;;
        esac
    done
}
main "$@"
WARP_GOOGLE_PAYLOAD_120
    bash -n "$script" && bash "$script" "$@"
)
warp_google_launch "$@"
