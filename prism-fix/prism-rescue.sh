#!/bin/sh
# Prism 断网急救：把劫持规则全部撤掉，恢复上网（不动配置、不删 profile）
# 用法：sh /tmp/prism-rescue.sh
set -u
echo "== 停止 Prism =="
/etc/init.d/prism disable 2>/dev/null
/etc/init.d/prism stop 2>/dev/null
sleep 1
pkill -f '/var/run/prism/config.yaml' 2>/dev/null

echo "== 清理 nft 劫持 =="
nft delete table inet prism 2>/dev/null && echo "  已删 table inet prism"
for c in input forward output; do
    rm -f "/etc/nftables.d/$c/95-prism.nft"
done
rm -f /var/run/prism/fw4-*.nft /var/run/prism/*.running

echo "== 清理路由/DNS 残留 =="
ip link show prism0 >/dev/null 2>&1 && ip link del prism0 2>/dev/null
while ip rule del pref 16390 2>/dev/null; do :; done
while ip rule del pref 16391 2>/dev/null; do :; done
ip route flush table 16390 2>/dev/null
ip route flush table 16391 2>/dev/null

echo "== 重载防火墙 =="
fw4 restart 2>/dev/null || /etc/init.d/firewall restart 2>/dev/null

echo "== 恢复系统 DNS =="
if [ -x /etc/init.d/dnsmasq ]; then
    /etc/init.d/dnsmasq restart 2>/dev/null
fi

echo "== 自检 =="
if nft list tables 2>/dev/null | grep -q 'table inet prism'; then
    echo "  [警告] table inet prism 仍存在，手动执行：nft delete table inet prism"
else
    echo "  已无 prism 防火墙表"
fi
echo "  DNS 解析测试："
nslookup www.baidu.com 2>/dev/null | tail -3 | sed 's/^/    /'
echo "  直连测试："
curl -s -o /dev/null -w "    baidu HTTP %{http_code}  用时 %{time_total}s\n" --max-time 10 http://www.baidu.com
echo
echo "上网应已恢复。Prism 已 disable，需要时再 /etc/init.d/prism enable。"
