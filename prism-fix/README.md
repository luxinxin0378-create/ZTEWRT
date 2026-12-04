# Prism 断网 / 规则集本地化 —— 设备端脚本

适用：装过本固件（luci-app-prism）的 F7005MV3 / SG350H，规则模式下国内网页打不开、TUN 报 120s 超时。
不需要重刷固件，直接在路由器上跑。

## 一、急救：先恢复上网

```sh
sh prism-rescue.sh
```

- 停用并 disable Prism（不会删任何配置和 profile）
- 删除 `table inet prism`、`/etc/nftables.d/*/95-prism.nft`、prism0 及残留路由
- 重启 fw4 / dnsmasq，最后自测百度与 DNS

想再开 Prism：`/etc/init.d/prism enable && /etc/init.d/prism start`

## 二、治本：规则集本地化

先看会改什么（不动文件）：

```sh
sh prism-provider-patch.sh --dry-run
```

输出里重点看两段：

- `== 规则集文件 ==`：`/etc/prism/providers/` 下有几个文件。缺的先用 U 盘或 wget 放进去
- `[跳过]` 行：本地文件不存在的 provider 会保留远程 `url:`，不强行改

确认无误后正式执行：

```sh
sh prism-provider-patch.sh
```

它会做三件事：

1. 检查 `/etc/prism/providers/` 有没有订阅需要的规则集文件
2. 补软链 `/var/run/prism/providers -> /etc/prism/providers`
3. 把 profile 里每个 provider 的 `url:` 和 `interval:` 删掉，`path:` 改成绝对路径，之后只读本地文件，不再联网拉 jsdelivr

脚本幂等，可重复跑；改动前会留 `.bak.<时间戳>` 备份，回滚直接把备份复制回去。

## 三、注意

- **不要重新导入订阅**。导入只替换 `proxies` / `proxy-groups` / `rules`，但会覆盖 `dns:` 段（`respect-rules`、DNS 绑代理组那套会丢），国内会再次全断
- 换节点只改 `proxies` 和策略组即可
- 新固件（含预置规则集 + 软链补丁）刷完后这两个脚本都不需要跑
