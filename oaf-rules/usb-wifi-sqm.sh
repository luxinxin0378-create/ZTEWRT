#!/bin/sh
# ZTEWRT 针对"USB 随身 WiFi / 4G5G 蜂窝 WAN"的 SQM-NPU 优化配置
# 适用：Build 36+（源码 9aaf1b6d97 起，含 NPU offload 流量计费修复）
# 用法：SSH 登录路由器，执行  sh usb-wifi-sqm.sh
# 说明：全部为运行时 UCI 配置，不需要重新编译固件；重刷会保留在 overlay 里。

# ============ 使用前必填：按你随身 WiFi 的实测带宽填写 ============
# 单位 kbit/s。填 0 = 不限速（此时 autorate 不会启动）。
# 取值建议：用测速得到稳定值后，下行填 92%~96%，上行填 90%~95%。
# 例：实测下行 80Mbps / 上行 20Mbps  ->  DOWN=75000  UP=19000
# 蜂窝网络波动大，autorate 会在 DOWN/UP 基准上动态伸缩，所以基准不要填太保守，
# 否则会把正常速率当成上限；也不要填得远超实际，否则拥塞时来不及压。
DOWN=75000
UP=19000

# 反射器：选延迟稳定、运营商内网可达的国内节点。三个轮换可抗单点丢包。
REFL="223.5.5.5 119.29.29.29 114.114.114.114"

echo "==> 写入 sqm-npu 配置（基准 下行 ${DOWN} / 上行 ${UP} kbit/s）"

# --- 基础：开启 + 自动探测 USB WAN ---
uci -q set sqm-npu.wan.enabled=1
uci -q set sqm-npu.wan.wan_ifname=''        # 留空自动探测（usb0/wwan/ndis/pppoe-wan 均可）
uci -q set sqm-npu.wan.download="$DOWN"
uci -q set sqm-npu.wan.upload="$UP"
uci -q set sqm-npu.wan.profile=smart        # 智能队列优先（OAF 规则划分 Q0-Q7）

# --- 下行 BT/Bulk 压制：蜂窝带宽小且波动，用 auto 三阶而非恒定 police ---
uci -q set sqm-npu.wan.ds_bt_mode=auto
uci -q set sqm-npu.wan.ds_bt_percent=70     # 默认 65 -> 70，避免把正常下载压太狠
uci -q set sqm-npu.wan.ds_bulk_percent=85

# --- 队列权重：用"智能均衡推荐"预设，控制流(Q0)优先，P2P(Q7)垫底 ---
uci -q set sqm-npu.wan.wan_weights='245760 65536 65536 16384 16384 16384 4096 1536'
uci -q set sqm-npu.wan.strict_q0=0
uci -q set sqm-npu.wan.q0_cap_percent=25    # Q0 上限 25%，防止控制流饿死其他队列

# --- Autorate：动态调速（关键：必须有 upload/download > 0 才生效）---
uci -q set sqm-npu.wan.autorate=1
uci -q set sqm-npu.wan.autorate_reflectors="$REFL"
uci -q set sqm-npu.wan.autorate_inc_ms=8    # 延迟增量上限，默认5->8，蜂窝抖动放宽
uci -q set sqm-npu.wan.autorate_dec_ms=20   # 拥塞延迟下限，默认12->20，减少误降
uci -q set sqm-npu.wan.autorate_min_pct=60  # 最低降到基准60%，不要像默认35%那样掉太狠
uci -q set sqm-npu.wan.autorate_max_pct=105

# --- DSCP：蜂窝运营商常写脏 DSCP，硬件清零避免干扰 NPU 分类和 Wi-Fi WMM ---
uci -q set sqm-npu.wan.trust_dscp=0         # 不信任内网 DSCP（严格按 OAF 规则）
uci -q set sqm-npu.wan.wash_dscp_down=1     # 下行入内网清零 CS0
uci -q set sqm-npu.wan.wash_dscp_up=0

# --- OAF 规则库 + DNS nftset 首包加速 ---
uci -q set sqm-npu.wan.enable_oaf_db=1
uci -q set sqm-npu.wan.enable_custom_oaf=1
uci -q set sqm-npu.wan.enable_dns_sets=1

uci -q commit sqm-npu

echo "==> 应用配置"
/etc/init.d/sqm-npu enable >/dev/null 2>&1
/etc/init.d/sqm-npu restart

sleep 2
echo "==> 当前状态（节选）"
/usr/sbin/sqm-npu-ctl status 2>/dev/null | head -60 || echo "status 读取失败，请到 LuCI -> 网络 -> ZTE SQM 查看"

echo ""
echo "完成。建议观察 30 分钟，看是否还会降到 8Mbps 以下。"
echo "若仍会降速，基本可判定为随身 WiFi 设备侧降档/过热，SQM 无法根治，见后续链路恢复方案。"
