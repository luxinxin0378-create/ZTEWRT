#!/bin/sh
# Prism 启动诊断：只读，不改任何配置
# 用法：sh /tmp/prism-doctor.sh
set -u
SVC=/etc/init.d/prism
CTL=/usr/libexec/prism/prism-ctl
[ -x "$CTL" ] || CTL=/usr/libexec/prism/prism-ctl

echo "===== 1. 服务是否启用 ====="
en=$(uci -q get prism.config.enabled)
echo "  config enabled = ${en:-<未设置>}"
[ "${en:-0}" = "1" ] || echo "  >>> 未启用！执行：uci set prism.config.enabled='1'; uci commit prism; $SVC enable; $SVC start"

echo
echo "===== 2. procd 状态 ====="
if $SVC running >/dev/null 2>&1; then echo "  running"; else echo "  NOT running"; fi
ps w 2>/dev/null | grep -E "mihomo|prism" | grep -v grep | head -5 || true
echo "  --- 核心进程 ---"
pgrep -af mihomo | head -3 || echo "  无 mihomo 进程"

echo
echo "===== 3. 核心二进制 ====="
$CTL resolve-core 2>/dev/null || echo "  resolve-core 无输出"
ls -l /etc/prism/core/ 2>/dev/null | head -5

echo
echo "===== 4. 运行时配置 ====="
ls -l /var/run/prism/config.yaml /var/run/prism/providers 2>/dev/null
echo "  --- TUN/DNS/规则数 ---"
grep -nE "^tun:|^dns:|  enable: true|respect-rules|fake-ip|external-controller" /var/run/prism/config.yaml 2>/dev/null | head -10
echo "  rule-providers 条数: $(awk '/^rule-providers:/{f=1;next} f&&/^[A-Za-z]/{exit} f&&/^  [^ ]/{c++} END{print c+0}' /var/run/prism/config.yaml 2>/dev/null)"
echo "  仍含远程 url 的 provider 行数: $(grep -c '^    url:' /var/run/prism/config.yaml 2>/dev/null || echo 0)"

echo
echo "===== 5. TUN 设备与模块 ====="
ls -l /dev/net/tun 2>&1
lsmod 2>/dev/null | grep -E "npu_tun|tun" || echo "  npu_tun 未在 lsmod"
ip -br a show prism0 2>&1 | head -2
ip link show prism0 >/dev/null 2>&1 && echo "  接口存在" || echo "  接口不存在"

echo
echo "===== 6. 最近日志（prism）====="
logread -e prism 2>/dev/null | tail -25 | sed 's/^/  /' || echo "  无"

echo
echo "===== 7. 最近日志（mihomo/内核）====="
logread 2>/dev/null | grep -iE "mihomo|tun|rule-set|provider" | tail -20 | sed 's/^/  /'

echo
echo "===== 8. 手工试跑核心（10 秒）====="
CORE="$($CTL resolve-core 2>/dev/null)"
if [ -n "$CORE" ] && [ -x "$CORE" ]; then
    echo "  核心: $CORE"
    echo "  ---- 配置检查 mihomo -t ----"
    timeout 30 "$CORE" -t -d /var/run/prism -f /var/run/prism/config.yaml 2>&1 | tail -15 | sed 's/^/    /'
    echo "  ---- 前台运行 8 秒看报错 ----"
    timeout 8 "$CORE" -d /var/run/prism -f /var/run/prism/config.yaml 2>&1 | head -30 | sed 's/^/    /'
    echo "    (超时退出属正常)"
else
    echo "  找不到可执行核心"
fi
