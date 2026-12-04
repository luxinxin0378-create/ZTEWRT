#!/bin/sh
# ============================================================
# Prism 规则集本地化补丁（设备上直接跑，无需刷机、无需联网）
#
# 作用：把 profile 里的 rule-providers 从「远程 URL」改成「本地文件」，
#       根除规则模式启动时卡在拉 jsdelivr → 120s TUN 超时 → 全网黑洞。
#
# 用法：
#   sh /tmp/prism-provider-patch.sh --dry-run   # 先看会改什么，不动文件
#   sh /tmp/prism-provider-patch.sh             # 打补丁并重启 Prism
#
# 幂等：已改过的 provider 自动跳过，可重复执行
# 回滚：每个被改文件旁边留 .bak.<时间戳>
# ============================================================
set -u

PROVIDERS="/etc/prism/providers"
PROFILES_DIR="/etc/prism/profiles"
LINK="/var/run/prism/providers"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

log() { printf '%s\n' "$*"; }
die() { printf '[错误] %s\n' "$*" >&2; exit 1; }

[ -d "/etc/prism" ] || die "找不到 /etc/prism，本机没装 Prism？"

# ---------- 1. 预置规则集文件 ----------
log "== 规则集文件 =="
n=0
if [ -d "$PROVIDERS" ]; then
    n=$(ls -1 "$PROVIDERS" 2>/dev/null | wc -l | tr -d ' ')
    log "  $PROVIDERS 下 $n 个文件"
    ls -1 "$PROVIDERS" 2>/dev/null | sed 's/^/    /'
else
    log "  [缺少] $PROVIDERS 不存在（这个固件没预置规则集）"
    log "  请先把规则集文件放进该目录，否则本补丁不生效"
fi

# ---------- 2. 软链（覆盖刷机后被升级钩子删掉的情况）----------
if [ "$n" -gt 0 ]; then
    mkdir -p /var/run/prism
    if [ "$(readlink "$LINK" 2>/dev/null)" != "$PROVIDERS" ]; then
        log "== 软链 =="
        log "  $LINK -> $PROVIDERS"
        if [ "$DRY" -eq 0 ]; then
            rm -rf "$LINK" 2>/dev/null
            ln -sfn "$PROVIDERS" "$LINK"
        fi
    fi
fi

# ---------- 3. 改写 profile ----------
log "== 改写 profile =="
found=0
changed=0

for prof in "$PROFILES_DIR"/*.yaml /etc/prism/*.yaml; do
    [ -f "$prof" ] || continue
    grep -q '^rule-providers:' "$prof" 2>/dev/null || continue
    found=1

    # 两段输出：
    #   name|本地绝对路径         → 可本地化（文件存在才采用，由外层过滤）
    #   ?name|原 url|原 path      → 找不到对应文件，需人工指定
    map=$(FLIST="$(/bin/ls -1 "$PROVIDERS" 2>/dev/null | tr '\n' ' ')" awk -v dir="$PROVIDERS" '
        function flush() {
            if (name == "" || url !~ /^https?:/) { name=""; path=""; url=""; return }
            f = url; sub(/[?#].*$/, "", f); sub(/.*\//, "", f)
            if (f ~ /\.(yaml|yml|txt|list|mrs)$/) {
                print name "|" dir "/" f
            } else if (path != "") {
                g = path; sub(/.*\//, "", g)
                if (g ~ /\.(yaml|yml|txt|list|mrs)$/) print name "|" dir "/" g
                else print "?" name "|" url "|" path
            } else {
                print "?" name "|" url "|"
            }
            name = ""; path = ""; url = ""
        }
        # 上游订阅常把 provider 名写成「哈希_类型」，与本地文件名对不上。
        # 优先按 名字 → 本地文件名，再按类型(domain/ipcidr/port) 后缀匹配，
        # 每次只在「同类且尚未被占用」的文件里挑，避免互相抢。
        function guess(sfx,   i, k, c, pfx, both, low) {
            c = 0; k = ""; both = 0
            pfx = tolower(name)
            sub(/_(domain|classical_ip|classical|ip|port)$/, "", pfx)
            for (i = 1; i <= nfile; i++) {
                low = tolower(files[i])
                if (low !~ sfx "$") continue
                # 前缀对得上的直接定案，避免多个同类文件互相抢
                if (pfx != "" && index(low, pfx "_") == 1) { k = files[i]; both = 1; break }
                if (!used_file[files[i]]) { c++; k = files[i] }
            }
            if (both || c == 1) {
                used_file[k] = 1
                print name "|" dir "/" k
            } else {
                print "?" name "|" url "|" path
            }
        }
        function settle(   t) {
            if (name == "" || url !~ /^https?:/) { name=""; path=""; url=""; return }
            t = ""; if (path != "") { t = path }
            # 先按名字/路径里的类型尾巴判断（Custom_Proxy_Domain / Game_Download_CDN_Classical_IP ...）
            if (name ~ /_Port$/ || t ~ /_port/) { guess("_port\\.yaml"); name=""; path=""; url=""; return }
            if (name ~ /_Classical_IP$/ || t ~ /_classical_ip/) { guess("_classical_ip\\.yaml"); name=""; path=""; url=""; return }
            if (name ~ /_Domain$/ || t ~ /_domain/) { guess("_domain\\.mrs"); name=""; path=""; url=""; return }
            # 纯哈希名（如 13512472527164507696_domain），也按类型匹配
            if (name ~ /^[0-9a-f]+_domain$/) { guess("_domain\\.mrs"); name=""; path=""; url=""; return }
            if (name ~ /^[0-9a-f]+_(ip|classical)$/) { guess("_classical_ip\\.yaml"); name=""; path=""; url=""; return }
            flush()
        }
        function fx() { flush() }
        BEGIN {
            nfile = split(ENVIRON["FLIST"], flist, " ")
            for (i = 1; i <= nfile; i++) files[i] = flist[i]
        }
        /^[A-Za-z0-9_.-]+[[:space:]]*:[[:space:]]*$/ {
            if (pr) { fx(); next }
            flush(); pr = ($0 ~ /^rule-providers[[:space:]]*:/); next
        }
        !pr { next }
        /^  [A-Za-z0-9_.-]+[[:space:]]*:[[:space:]]*$/ {
            fx()
            name = $0; sub(/^[[:space:]]*/, "", name); sub(/[[:space:]]*:.*$/, "", name)
            next
        }
        {
            t = $0; sub(/^[[:space:]]*/, "", t)
            if (t ~ /^url:/)  { url = t;  sub(/^url:[[:space:]]*/,  "", url);  gsub(/["\047]/, "", url) }
            if (t ~ /^path:/) { path = t; sub(/^path:[[:space:]]*/, "", path); gsub(/["\047]/, "", path) }
        }
        END { fx() }
    ' "$prof"
    )

    [ -n "$map" ] || continue
    log "  $(basename "$prof"): 远程 provider 待本地化"

    # 按 URL 文件名核对本地文件；拿不到文件名或文件缺失的列为「需指定」
    cand="/tmp/.prism_cand.$$"
    printf '%s\n' "$map" > "$cand"
    ok_map=""
    miss_map=""
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        case "$line" in
            '?'*)
                miss_map="${miss_map}${line#?}
"
                rest=${line#?}
                printf '    [需指定]  %-32s %s\n' "${rest%%|*}" "本地找不到对应文件，见下方手工步骤"
                ;;
            *)
                pn=${line%%|*}
                pt=${line#*|}
                if [ -s "$pt" ]; then
                    ok_map="${ok_map}${line}
"
                    # 排版：每个条目独立一行（BusyBox read 对长行有截断风险）
                    printf '    改用本地  %s\n               ->  %s\n' "$pn" "$pt"
                else
                    miss_map="${miss_map}?${pn}|${pt}|
"
                    log "    [缺失]    $pn  本地无 $pt"
                fi
                ;;
        esac
    done < "$cand"
    rm -f "$cand"

    if [ -n "$miss_map" ]; then
        log ""
        log "    ---- 以下 provider 无法自动本地化（$prof）----"
        log "    先看本地文件里哪个跟它匹配："
        ls -1 "$PROVIDERS" 2>/dev/null | sed 's/^/      /'
        log "    然后逐个改，例："
        log "      cp $PROVIDERS/<对应文件> $PROVIDERS/<期望文件名>"
        log "    改完重跑本脚本即可。"
        log ""
    fi

    [ -n "$ok_map" ] || continue

    if [ "$DRY" -eq 1 ]; then
        log "    (干跑，未写入)"
        continue
    fi

    bak="$prof.bak.$(date +%Y%m%d%H%M%S)"
    cp -f "$prof" "$bak" || die "备份失败：$prof"
    printf '%s' "$ok_map" > "/tmp/.prism_prov.$$"

    awk -v mapfile="/tmp/.prism_prov.$$" '
        BEGIN {
            while ((getline l < mapfile) > 0) {
                i = index(l, "|")
                if (i > 0) tgt[substr(l, 1, i-1)] = substr(l, i+1)
            }
            close(mapfile)
        }
        /^[A-Za-z0-9_-]+[[:space:]]*:/ { cur = ""; pr = ($0 ~ /^rule-providers[[:space:]]*:/); print; next }
        !pr { print; next }
        /^  [A-Za-z0-9_.-]+[[:space:]]*:[[:space:]]*$/ {
            nm = $0; sub(/^[[:space:]]*/, "", nm); sub(/[[:space:]]*:.*$/, "", nm)
            cur = (nm in tgt) ? nm : ""
            print; next
        }
        {
            t = $0; sub(/^[[:space:]]*/, "", t)
            if (cur != "" && t ~ /^url:/)  next
            if (cur != "" && t ~ /^interval:/) next
            if (cur != "" && t ~ /^type:[[:space:]]*http[[:space:]]*$/) {
                ind = $0; sub(/[^ ].*$/, "", ind)
                print ind "type: file"; next
            }
            if (cur != "" && t ~ /^path:/) {
                ind = $0; sub(/[^ ].*$/, "", ind)
                # mihomo 有 SAFE_PATHS 限制，只认工作目录 /var/run/prism 下的相对
                # 路径；/var/run/prism/providers 已软链到 /etc/prism/providers，
                # 所以必须写 ./providers/xxx，绝不能写绝对路径（会被拒绝启动）。
                f = tgt[cur]; sub(/^.*\//, "", f)
                print ind "path: ./providers/" f; next
            }
            print
        }
    ' "$bak" > "$prof"

    rm -f "/tmp/.prism_prov.$$"
    changed=$((changed + 1))
    log "    已写入，备份：$bak"
done

if [ "$found" -eq 0 ]; then
    log "  未找到含 rule-providers 的 profile"
    log "  目录：$PROFILES_DIR  当前 active_profile：$(uci -q get prism.config.active_profile)"
    log "  若订阅刚导入，先在 LuCI 点「应用」生成 profile，再跑本脚本"
fi

# ---------- 4. 结构自检：每个 provider 必须有 url 或 path ----------
log "== 自检 =="
for prof in "$PROFILES_DIR"/*.yaml; do
    [ -f "$prof" ] || continue
    bad=$(awk '
        /^rule-providers[[:space:]]*:/ { pr=1; total=0; ok=0; next }
        pr && /^[A-Za-z0-9_-]+[[:space:]]*:/ {
            if (total>0 && ok==0) b++
            pr=0; next
        }
        pr && /^  [A-Za-z0-9_.-]+[[:space:]]*:[[:space:]]*$/ {
            if (total>0 && ok==0) b++
            total++; ok=0; next
        }
        pr && /^[[:space:]]+(url|path):/ { ok=1 }
        END { if (pr && total>0 && ok==0) b++; print b+0 }
    ' "$prof")
    if [ "${bad:-0}" -gt 0 ]; then
        log "  [警告] $(basename "$prof")：$bad 个 provider 既无 url 也无 path"
    else
        log "  OK     $(basename "$prof")"
    fi
done

if [ "$DRY" -eq 1 ]; then
    log "== 干跑结束，未做任何修改 =="
    exit 0
fi

# ---------- 5. 重启并自检 ----------
if [ "$changed" -gt 0 ]; then
    log "== 重启 Prism =="
    /etc/init.d/prism restart
    sleep 2
    log "  等待 TUN 建立（最多 30 秒）..."
    i=0
    while [ "$i" -lt 30 ]; do
        if ip link show prism0 2>/dev/null | grep -q "state UP"; then
            log "  [OK] prism0 已 UP（${i}s）"
            break
        fi
        sleep 1
        i=$((i + 1))
    done
    if [ "$i" -ge 30 ]; then
        log "  [失败] 30 秒内 prism0 未 UP，看日志：logread -e prism | tail -30"
    fi
    log "  最近日志："
    logread -e prism 2>/dev/null | tail -12 | sed 's/^/    /'
else
    log "没有改动，未重启"
fi
