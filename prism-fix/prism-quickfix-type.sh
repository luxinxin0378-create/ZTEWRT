#!/bin/sh
# 把 profile 里 rule-providers 段的 type: http 改为 type: file
# 本地文件模式必须用 file，否则 mihomo 会按 http 去解析（即使没有 url 也按远程处理）
set -u
P="/etc/prism/profiles/default.yaml"
[ -f "$P" ] || { echo "找不到 $P"; exit 1; }
n=$(awk '/^rule-providers:/{f=1;next} f&&/^[A-Za-z]/{f=0} f&&/^[[:space:]]*type:[[:space:]]*http[[:space:]]*$/{c++} END{print c+0}' "$P")
echo "待改 type: http 的 provider: $n 个"
if [ "$n" -eq 0 ]; then echo "无需修改"; exit 0; fi
cp -f "$P" "$P.bak.type.$(date +%Y%m%d%H%M%S)"
awk '/^rule-providers:/{f=1;print;next} f&&/^[A-Za-z]/{f=0} f&&/^[[:space:]]*type:[[:space:]]*http[[:space:]]*$/{sub(/http/,"file")} {print}' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
echo "已修改，重新生成配置并重启 Prism..."
/usr/libexec/prism/prism-ctl prepare
/etc/init.d/prism start
sleep 8
echo "=== TUN 状态 ==="
ip -br a show prism0 2>&1
echo "=== 最近错误 ==="
cat /var/run/prism/last_error.log 2>/dev/null || echo "(无)"
