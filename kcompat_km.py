#!/usr/bin/env python3
"""
为 QMI WWAN 驱动源码打新内核兼容补丁（幂等，可重复执行）。

背景：immortalwrt/packages 里的 qmi_wwan_q-1.2.9 / qmi_wwan_f-1.0.5 是针对
5.x/6.1 写的，在 ZWRT 的 Linux 7.3.7 上会因下列 API 变更编译失败：

  hrtimer_init()                        6.15 删除 -> hrtimer_setup()
  strlcpy()                             6.8 删除  -> strscpy()
  u64_stats_fetch_begin_irq()           6.12 改名 -> 去掉 _irq
  struct usbnet::bh / tasklet           6.17 删除 -> 驱动自带 bh 处理逻辑
  CONFIG_PINCTRL_IPQ* 平台探测          误判 QSDK -> 引用不存在的 rmnet_nss_callbacks

用法：
  python3 kcompat_km.py <源文件或目录>                      # 就地打补丁
  python3 kcompat_km.py --inject <包Makefile> <源路径>      # 把调用注入 Build/Compile
"""
import os
import re
import sys

HIT = []
ERR = []


def sub(path, pat, repl, flags=0, tag=""):
    with open(path, "r", encoding="utf-8", errors="surrogateescape") as f:
        s = f.read()
    s2, n = re.subn(pat, repl, s, flags=flags)
    if n:
        with open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(s2)
        HIT.append("%s x%d" % (tag, n))
    return n


# 打完补丁后源码里绝不能再出现的旧 API（出现即视为补丁失效）
FORBIDDEN = [
    (r"\bhrtimer_init\s*\(", "hrtimer_init"),
    (r"\bstrlcpy\s*\(", "strlcpy"),
    (r"\bu64_stats_fetch_begin_irq\s*\(", "u64_stats_fetch_begin_irq"),
    (r"\bu64_stats_fetch_retry_irq\s*\(", "u64_stats_fetch_retry_irq"),
    (r"->usbnet_bh\s*=\s*\w+->bh\s*;", "usbnet_bh = dev->bh"),
    (r"tasklet_init\(\s*&\w+->bh\s*,", "tasklet_init(&dev->bh)"),
    (r"&[A-Za-z0-9_>\-]*->bh\s*\)", "cb(&dev->bh)"),
]


def verify(path):
    with open(path, "r", encoding="utf-8", errors="surrogateescape") as f:
        s = f.read()
    bad = []
    for pat, name in FORBIDDEN:
        for m in re.finditer(pat, s):
            line = s[s.rfind("\n", 0, m.start()) + 1: s.find("\n", m.start())]
            if "kcompat" in line:
                continue
            # 被 "#if 0 /* kcompat ... */" 包住的行同样算已处理（块内最多 8 行）
            head = s[:m.start()].split("\n")[-9:]
            if any("kcompat" in h for h in head):
                continue
            bad.append((name, s[:m.start()].count("\n") + 1))
    return bad


def patch_file(path):
    base = os.path.basename(path)

    # 1) hrtimer_init(...) + .function 赋值 -> hrtimer_setup(...)
    #    现代内核写法：hrtimer_setup(timer, callback, clock, mode)
    sub(path,
        r"hrtimer_init\(\s*&\s*([A-Za-z0-9_>\-\.]+)\s*,\s*(CLOCK_[A-Z_]+)\s*,\s*(HRTIMER_MODE_[A-Z_]+)\s*\)\s*;\s*\n"
        r"[ \t]*([A-Za-z0-9_>\-\.]+)\.function\s*=\s*([A-Za-z0-9_]+)\s*;",
        r"hrtimer_setup(&\1, \5, \2, \3);",
        flags=re.M, tag=base + ":hrtimer_init->hrtimer_setup")

    # 2) 残余的裸 hrtimer_init（无 .function 紧跟）-> 注释掉，避免隐式声明
    sub(path,
        r"^([ \t]*)hrtimer_init\((.*)$",
        r"\1/* kcompat: hrtimer_init() removed in 6.15, 调用已封禁 */",
        flags=re.M, tag=base + ":hrtimer_init(dead)")

    # 4) strlcpy -> strscpy
    sub(path, r"\bstrlcpy\s*\(", "strscpy(", tag=base + ":strlcpy->strscpy")

    # 4b) u64_stats_fetch_*_irq
    #     6.12 起内核把 _irq 变体改名成不带 _irq 的版本（seqcount 已隐含关中断）。
    #     驱动里"自己定义 _irq 包装函数"的写法必须整段删掉：直接重命名会和内核
    #     inline 函数撞名 -> "redefinition of u64_stats_fetch_begin"。
    #     顺序很重要：先删定义，再改调用点。
    for fn in ("u64_stats_fetch_begin_irq", "u64_stats_fetch_retry_irq"):
        sub(path,
            r"^static\s+inline[^\n]*\b" + fn + r"\s*\([^)]*\)\s*\n\{\n[^}]*?\n\}\n",
            "/* kcompat: %s() 已在 6.12 删除，内核自带同名（无 _irq）版本 */\n" % fn,
            flags=re.M | re.S, tag=base + ":drop-def(" + fn + ")")
    sub(path, r"\bu64_stats_fetch_begin_irq\s*\(", "u64_stats_fetch_begin(",
        tag=base + ":u64_stats_fetch_begin_irq")
    sub(path, r"\bu64_stats_fetch_retry_irq\s*\(", "u64_stats_fetch_retry(",
        tag=base + ":u64_stats_fetch_retry_irq")

    # 5) struct usbnet::bh 已移除（6.17）
    #    usbnet_bh() 里 "#if LINUX_VERSION_CODE > 5.8.0" 是回调式调用
    #    t->callback(&dev->bh)，既不是赋值也不是 tasklet_init，
    #    所以单独按条件编译行封掉（连带 t->callback 失效，退回老式 t->func）。
    sub(path,
        r"^#if\s*\(?\s*LINUX_VERSION_CODE\s*>\s*KERNEL_VERSION\(\s*5\s*,\s*8\s*,\s*0\s*\)\s*\)?.*$",
        "#if 0 /* kcompat: usbnet::bh removed in 6.17 */",
        flags=re.M, tag=base + ":5.8.0-callback-block")
    sub(path,
        r"^([ \t]*)[A-Za-z0-9_>\-]+->usbnet_bh[ \t]*=[ \t]*[A-Za-z0-9_]+->bh[ \t]*;[ \t]*$",
        r"\1/* kcompat: dev->bh removed in 6.17 */",
        flags=re.M, tag=base + ":usbnet_bh assign")
    sub(path,
        r"^([ \t]*)tasklet_init\(\s*&[A-Za-z0-9_]+->bh\s*,.*$",
        r"\1/* kcompat: tasklet_init(dev->bh) removed in 6.17 */",
        flags=re.M, tag=base + ":tasklet_init(bh)")
    sub(path,
        r"^([ \t]*)tasklet_(schedule|kill|disable|enable)\(\s*&[A-Za-z0-9_]+->bh\s*\)\s*;[ \t]*$",
        r"\1/* kcompat: dev->bh tasklet removed in 6.17 */",
        flags=re.M, tag=base + ":tasklet(bh)")
    # usbnet_bh() 函数若变孤儿，加 __maybe_unused 防 -Wunused-function
    sub(path,
        r"^(static void)\s+usbnet_bh\(",
        r"\1 __maybe_unused usbnet_bh(",
        flags=re.M, tag=base + ":usbnet_bh __maybe_unused")

    # 6) QCA NSS 平台探测
    #    驱动用 "#if defined(CONFIG_PINCTRL_IPQ807x) || ... IPQ5018 || IPQ8074"
    #    判断"跑在 QSDK 上"，一旦成立就 #define CONFIG_QCA_NSS_DRV 并 extern
    #    引用 rmnet_nss_callbacks。该符号只存在于 QCA rmnet-nss 驱动，
    #    ZX279133 内核根本没有 -> modpost "undefined!"，整包失败。
    #    封掉后 nss_cb 恒为 NULL，驱动自动走普通 memcpy 路径，功能不受影响。
    sub(path,
        r"^#if\s+defined\(\s*CONFIG_PINCTRL_IPQ[^\n]*$",
        "#if 0 /* kcompat: QCA NSS 平台探测，ZX279133 无 rmnet_nss_callbacks */",
        flags=re.M, tag=base + ":drop-QCA-NSS")


INJECT_MARK = "kcompat_km.py"


def inject(makefile, src):
    """把补丁调用插进包 Makefile 的 Build/Compile 里。

    为什么不用追加 define Build/Prepare：
      package.mk 里的 .prepared 规则在 include 时就已把 $(Build/Prepare) 展开，
      包 Makefile 末尾再追加 define Build/Prepare 已经晚了，完全无效。
      而 Build/Compile 由 KernelPackage 在文件末尾 eval 时才展开，改它一定生效。
    """
    with open(makefile, "r", encoding="utf-8", errors="surrogateescape") as f:
        s = f.read()
    if INJECT_MARK in s:
        print("[kcompat] 注入已存在，跳过: %s" % makefile)
        return 0
    hook = ("\t@echo \"[kcompat] 打补丁 $(PKG_BUILD_DIR)/" + src + "\"\n"
            "\tpython3 /tmp/kcompat_km.py $(PKG_BUILD_DIR)/" + src + "\n")
    lines = s.split("\n")
    out = []
    done = False
    for ln in lines:
        out.append(ln)
        if done:
            continue
        if ln.strip() == "define Build/Compile":
            out.append(hook.rstrip("\n"))
            done = True
    s2 = "\n".join(out)
    if not done:
        # 没有现成的 Build/Compile：在 KernelPackage eval 之前补一个
        idx = s2.find("$(eval $(call KernelPackage")
        if idx < 0:
            print("[kcompat] !! 找不到 Build/Compile 也找不到 KernelPackage: %s" % makefile)
            return 3
        block = "define Build/Compile\n%s\t+$(KERNEL_MAKE) M=\"$(PKG_BUILD_DIR)\" modules\nendef\n\n" % hook
        s2 = s2[:idx] + block + s2[idx:]
    with open(makefile, "w", encoding="utf-8", errors="surrogateescape") as f:
        f.write(s2)
    print("[kcompat] 已注入 Build/Compile 钩子: %s -> %s" % (makefile, src))
    return 0


def main(targets):
    if targets and targets[0] == "--inject":
        if len(targets) < 3:
            print("用法: kcompat_km.py --inject <包Makefile> <源文件名或子目录>")
            return 2
        return inject(targets[1], targets[2])
    files = []
    for t in targets:
        if os.path.isdir(t):
            for r, _d, fs in os.walk(t):
                for f in fs:
                    if f.endswith(".c"):
                        files.append(os.path.join(r, f))
        elif os.path.isfile(t):
            files.append(t)
        else:
            print("[kcompat] SKIP(不存在): %s" % t)
    if not files:
        print("[kcompat] 未找到任何 .c 源文件 —— 补丁未生效！")
        return 1
    for f in files:
        patch_file(f)
    print("[kcompat] 处理 %d 个文件: %s" % (len(files), ", ".join(os.path.basename(x) for x in files)))
    if HIT:
        for h in HIT:
            print("[kcompat]   命中 " + h)
    else:
        print("[kcompat] 无替换（源码已是新内核写法）")
    # 自检：补丁后仍残留旧 API 直接失败，避免白等 1.5 小时
    fatal = False
    for f in files:
        for name, ln in verify(f):
            print("[kcompat] !! 自检失败 %s:%d 仍残留 %s" % (f, ln, name))
            fatal = True
    if fatal:
        print("[kcompat] !! 补丁未完全生效，终止编译")
        return 2
    print("[kcompat] 自检通过：旧 API 已全部清除")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
