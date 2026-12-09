#!/bin/sh
# ============================================================================
# USB 随身 WiFi 降速诊断 + 链路恢复守护（可选，按需启用）
#
# 背景：用户现象 = "接 USB 随身 WiFi 正常，用一会降到 <8Mbps，重启后恢复"。
#       这类"重启恢复"多为设备侧降档/过热/USB 枚举状态问题，SQM 无法根治。
#       本脚本做两件事：
#         1) 每 60s 采样 WAN 实时速率 + 延迟，记录到日志，用于定位根因
#         2) 连续 N 次检测到速率低于阈值且延迟正常时，自动 ifdown/ifup WAN 恢复
#
# ⚠ 重要：默认只诊断、不自动恢复（ACTION=log）。确认阈值合理后再改 ACTION=recover。
#          误判会导致周期性断网，务必先观察日志。
# ============================================================================

# ---------- 可调参数 ----------
WAN_IF=''              # 留空=自动探测；也可填 usb0/wwan0/pppoe-wan 等
SAMPLE_INTERVAL=60     # 采样间隔（秒）
LOW_KBPS=8000          # 速率低于此值视为"降速"（8Mbps = 8000 kbit/s）
LOW_STREAK=3           # 连续几次低于阈值才触发，避免偶发抖动误判
HIGH_LATENCY_MS=300    # 延迟高于此值判为"真拥塞"，此时不重拨（交给 SQM）
PING_TARGET='223.5.5.5'
ACTION='log'           # log=只记录  |  recover=自动 ifdown/ifup WAN
LOG_FILE='/tmp/usb-wifi-watchdog.log'
STATE='/tmp/usb-wifi-low-streak'

# ---------- 自动探测 WAN ----------
detect_wan() {
    [ -n "$WAN_IF" ] && { echo "$WAN_IF"; return; }
    local d
    for d in $(ls /sys/class/net 2>/dev/null); do
        case "$d" in lo|br-*|wlan*|eth*|pon*|lan*) continue;; esac
        # 优先 USB 网卡 / 蜂窝接口
        case "$d" in usb*|wwan*|3g*|4g*|5g*|rmnet*|qmi*|ndis*|rndis*) echo "$d"; return;; esac
    done
    # 退而求其次：默认路由出接口
    ip route 2>/dev/null | awk '/^default/{print $5; exit}'
}

# ---------- 采样瞬时速率（取 /sys/class/net/<if>/statistics 差值，kbit/s）----------
read_bytes() {
    local if="$1" dir="$2"
    cat "/sys/class/net/$if/statistics/${dir}_bytes" 2>/dev/null || echo 0
}

measure_rate() {
    local if="$1" b1 b2
    b1=$(read_bytes "$if" rx)
    sleep 5
    b2=$(read_bytes "$if" rx)
    echo $(( (b2 - b1) * 8 / 5 / 1000 ))   # kbit/s
}

# ---------- 采样延迟（ICMP，ms）----------
measure_latency() {
    ping -c 1 -W 2 "$PING_TARGET" 2>/dev/null | awk -F'time=' '/time=/{split($2,a," "); print int(a[1]); exit}'
}

# ---------- 恢复动作 ----------
recover_wan() {
    local if="$1"
    logger -t usb-wifi-watchdog "降速确认，重拨 WAN 接口 $if"
    ifdown "$if" >/dev/null 2>&1
    sleep 3
    ifup "$if" >/dev/null 2>&1
    # 顺带触发 SQM 重载（固件 hotplug  normally 会做，这里兜底）
    /etc/init.d/sqm-npu reload >/dev/null 2>&1 || true
    logger -t usb-wifi-watchdog "WAN $if 已重拨"
}

# ---------- 主循环 ----------
IF=$(detect_wan)
[ -n "$IF" ] || { echo "未找到 WAN 接口，退出"; exit 1; }
echo "$(date '+%F %T') 监控 WAN=$IF 阈值=${LOW_KBPS}kbit/s 动作=$ACTION" | tee -a "$LOG_FILE"

streak=0
while :; do
    rate=$(measure_rate "$IF")
    lat=$(measure_latency "$IF")
    [ -z "$lat" ] && lat=9999

    ts=$(date '+%F %T')
    if [ "$rate" -lt "$LOW_KBPS" ] && [ "$lat" -le "$HIGH_LATENCY_MS" ]; then
        streak=$((streak + 1))
        echo "$ts 速率=${rate}kbit/s 延迟=${lat}ms  低速率 streak=$streak" | tee -a "$LOG_FILE"
        if [ "$streak" -ge "$LOW_STREAK" ]; then
            if [ "$ACTION" = "recover" ]; then
                recover_wan "$IF"
            else
                logger -t usb-wifi-watchdog "连续 $streak 次降速（仅记录，未重拨）"
            fi
            streak=0
        fi
    else
        [ "$streak" -gt 0 ] && echo "$ts 速率恢复=${rate}kbit/s，清零 streak" | tee -a "$LOG_FILE"
        streak=0
    fi
    sleep "$SAMPLE_INTERVAL"
done
