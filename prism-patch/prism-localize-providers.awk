# 把 rule-providers 里的远程 http provider 改写为本地 file provider
# 用法：awk -v pdir=/etc/prism/providers -f localize.awk config.yaml > out
BEGIN {
    in_rp = 0
    nb = 0
    nfile = 0
}
function pick(sfx,   i, k, c, low, pfx) {
    c = 0; k = ""
    pfx = tolower(cur_name)
    sub(/_(domain|classical_ip|classical|ip|port)$/, "", pfx)
    for (i = 1; i <= nfile; i++) {
        low = tolower(files[i])
        if (low !~ sfx "$") continue
        if (used[files[i]]) continue
        if (pfx != "" && index(low, pfx "_") == 1) { used[files[i]] = 1; return files[i] }
        c++; k = files[i]
    }
    if (c == 1) { used[k] = 1; return k }
    return ""
}
function flush(   i, t, typ, url, path, f, base, target, ind) {
    if (nb == 0) return
    typ = ""; url = ""; path = ""
    for (i = 1; i <= nb; i++) {
        t = buf[i]
        sub(/^[[:space:]]+/, "", t)
        if (t ~ /^type:/) { typ = t; sub(/^type:[[:space:]]*/, "", typ) }
        else if (t ~ /^url:/) { url = t; sub(/^url:[[:space:]]*/, "", url); gsub(/["\047]/, "", url) }
        else if (t ~ /^path:/) { path = t; sub(/^path:[[:space:]]*/, "", path); gsub(/["\047]/, "", path) }
    }
    cur_name = buf[1]
    sub(/^[[:space:]]*/, "", cur_name); sub(/:.*$/, "", cur_name)

    target = ""
    if (typ == "http" && url ~ /^https?:/) {
        # 1) url basename 精确匹配本地文件
        f = url
        sub(/[?#].*$/, "", f)
        sub(/.*\//, "", f)
        if (f ~ /\.(yaml|yml|txt|list|mrs)$/ && (f in localfiles) && !used[f]) {
            target = f; used[f] = 1
        }
        # 2) 按 provider 名类型后缀 + 前缀 + 占用标记匹配
        if (target == "") {
            low = tolower(cur_name)
            if (low ~ /_port$/) target = pick("_port\\.yaml")
            else if (low ~ /_classical_ip$/ || low ~ /_classical$/ || low ~ /_ip$/) target = pick("_classical_ip\\.yaml")
            else if (low ~ /_domain$/) target = pick("_domain\\.mrs")
        }
    }

    if (target != "") {
        ind = buf[1]; sub(/[^ ].*$/, "", ind)
        print buf[1]
        for (i = 2; i <= nb; i++) {
            t = buf[i]; sub(/^[[:space:]]+/, "", t)
            if (t ~ /^type:/) { print ind "  type: file"; continue }
            if (t ~ /^path:/) { print ind "  path: ./providers/" target; continue }
            if (t ~ /^url:/ || t ~ /^interval:/) continue
            print buf[i]
        }
        if (typ == "") print ind "  type: file"
        if (path == "" && typ != "") print ind "  path: ./providers/" target
    } else {
        for (i = 1; i <= nb; i++) print buf[i]
    }
    nb = 0
}
BEGIN {
    cmd = "ls -1 " pdir " 2>/dev/null"
    while ((cmd | getline fl) > 0) {
        sub(/^.*\//, "", fl)
        files[++nfile] = fl
        localfiles[fl] = 1
    }
    close(cmd)
}
/^[[:space:]]*rule-providers[[:space:]]*:/ {
    if (in_rp) flush()
    in_rp = 1
    print
    next
}
/^[A-Za-z0-9_-]+[[:space:]]*:/ {
    if (in_rp) { flush(); in_rp = 0 }
    print
    next
}
in_rp && /^  [A-Za-z0-9_.-]+[[:space:]]*:[[:space:]]*$/ {
    flush()
    buf[++nb] = $0
    next
}
in_rp && nb > 0 {
    buf[++nb] = $0
    next
}
{ print }
END { if (in_rp) flush() }
