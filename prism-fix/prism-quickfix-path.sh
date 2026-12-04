#!/bin/sh
# 修复 mihomo SAFE_PATHS 拒绝绝对路径：把 provider 的 path 改回相对路径
# 工作目录 /var/run/prism，providers 已软链到 /etc/prism/providers
set -u
P="/etc/prism/profiles/default.yaml"
[ -f "$P" ] || { echo "找不到 $P"; exit 1; }
n=$(grep -c 'path: /etc/prism/providers/' "$P" 2>/dev/null || echo 0)
echo "绝对路径 provider: $n 个"
if [ "$n" -eq 0 ]; then echo "无需修改"; else
  cp -f "$P" "$P.bak.path.$(date +%Y%m%d%H%M%S)"
  sed -i 's#path: /etc/prism/providers/#path: ./providers/#' "$P"
  echo "已改为相对路径 ./providers/xxx"
fi
echo "=== 当前 provider path ==="
grep -E '^  [A-Za-z0-9_]+:|^[[:space:]]+(type|path):' "$P" | head -30
echo "=== 重新生成配置并重启 ==="
/usr/libexec/prism/prism-ctl prepare
/etc/init.d/prism restart
sleep 8
echo "=== TUN 状态 ==="
ip -br a show prism0 2>&1
echo "=== 最近错误 ==="
cat /var/run/prism/last_error.log 2>/dev/null || echo "(无)"
