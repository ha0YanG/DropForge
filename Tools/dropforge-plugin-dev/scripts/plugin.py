#!/usr/bin/env python3
"""Create, statically check or archive a DropForge package. Never execute its entry."""
import argparse
import json
import os
import re
import stat
import sys
import unicodedata
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REF = ROOT / "references"
TEMPLATES = {"pack": "ZipPack.dropplugin", "convert": "AudioConvert.dropplugin"}

# Catch obvious violations in source and configuration. This is deliberately not
# considered proof of behavior: binaries, dynamic dispatch and dependencies need review.
NETWORK = re.compile(rb"(?i)\b(?:(?:https?|ftps?|sftp|wss?|rtsp)://|curl\b|wget\b|socket\b|"
                     rb"requests\b|urllib\b|httpx\b|aiohttp\b|urlsession\b|nwconnection\b|"
                     rb"websocket\b|fetch\s*\(|net/http\b|http\.client\b|axios\b)")
EDIT = re.compile(r"降噪|剪辑|裁剪|调色|去水印|加水印|改写|摘要|行数统计|翻译|转写|抠图|"
                  r"内容编辑|文本统计|变声|变速|"
                  r"(?i:\b(?:denoise|crop|translate|summarize|watermark)\b)")

def review_static(m, entries):
    require(m["network"] == any(a.get("networkRequests") for a in m["actions"]),
            "network 必须与所有动作的联网声明一致")
    for item in entries:
        if not item.is_file() or item.name == "manifest.json":
            continue
        data = item.read_bytes()
        if b"\0" not in data:
            require(not NETWORK.search(data), f"发现疑似网络调用或远端地址，禁止打包 · {item.name}")
    for action in m["actions"]:
        require(action["outputBehavior"] != "temp_browser" or action["operation"] == "unpack",
                "临时浏览仅用于解包")
        requests = action.get("networkRequests", [])
        require(len({r["id"] for r in requests}) == len(requests), "联网请求 ID 不可重复")
        require(sum(r["purpose"] == "service" for r in requests) <= 1, "每个动作最多一个文件接收服务")
        for r in requests:
            for key in ("name", "reason"):
                require(r[key].strip() and all(unicodedata.category(c) not in ("Cc", "Cf") for c in r[key]),
                        "请说明服务或资源名称和具体用途，不得含控制符")
            url = re.fullmatch(r"https://((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63})(/[A-Za-z0-9._~/-]*)?", r["url"])
            require(url and len(url[1]) <= 253 and not url[1].endswith(".local")
                    and not set((url[2] or "").split("/")).intersection({".",".."}),
                    "请使用固定 HTTPS 域名及路径，不得包含凭据、端口、重定向或查询参数")
            require(("sha256" in r) == (r["purpose"] == "resource"), "仅下载资源需要 SHA-256")
        labels = [m["name"], action["title"], action["id"]]
        for f in action.get("paramsUI") or []:
            labels.extend([f["label"], f["key"], *(f.get("options") or [])])
        require(not any(EDIT.search(text) for text in labels), "存在疑似内容编辑或分析动作")



def require(ok, error):
    if not ok:
        raise ValueError(error)


def unique_pairs(pairs):
    obj = {}
    for key, value in pairs:
        require(key not in obj, f"JSON 键重复 · {key}")
        obj[key] = value
    return obj


def bad_number(value):
    raise ValueError(f"无效 JSON 数字 · {value}")


def decode(data):
    return json.loads(data.decode("utf-8-sig"), object_pairs_hook=unique_pairs,
                      parse_constant=bad_number)


def read_manifest(path):
    st = path.lstat()
    require(stat.S_ISREG(st.st_mode) and st.st_size <= 262144, f"无效清单或超过 256 KiB · {path}")
    return decode(path.read_bytes())


def structure(obj, spec, path="$"):
    """Evaluate only the keywords in the bundled schema, never external schemas."""
    kind = {int: "integer", bool: "boolean", str: "string", list: "array",
            dict: "object", type(None): "null", float: "number"}[type(obj)]
    types = spec.get("type", kind)
    require(kind in (types if isinstance(types, list) else [types]), f"{path} 应为 {types}")
    if "const" in spec:
        require(obj == spec["const"], f"{path} 只支持 {spec['const']}")
    if "enum" in spec:
        require(any(type(v) is type(obj) and v == obj for v in spec["enum"]),
                f"{path} 可选值为 {spec['enum']}")
    if kind == "object":
        for key in spec.get("required", []):
            require(key in obj, f"{path} 缺少 {key}")
        for key, value in obj.items():
            if key in spec.get("properties", {}):
                structure(value, spec["properties"][key], path + "." + key)
            elif "type" in spec:
                print(f"提示 · 宿主忽略未知字段 {path}.{key}", file=sys.stderr)
        if "if" in spec:
            key, condition = next(iter(spec["if"]["properties"].items()))
            if obj.get(key) == condition["const"]:
                structure(obj, spec["then"], path)
    if kind == "array":
        require(spec.get("minItems", 0) <= len(obj) <= spec.get("maxItems", sys.maxsize),
                f"{path} 项数超出范围")
        if "items" in spec:
            for i, item in enumerate(obj):
                structure(item, spec["items"], f"{path}[{i}]")
    if kind == "integer":
        require(spec.get("minimum", -sys.maxsize) <= obj <= spec.get("maximum", sys.maxsize),
                f"{path} 数值超出范围")
    if kind == "string":
        obj.encode("utf-8")
        require(len(obj) <= spec.get("maxLength",sys.maxsize), f"{path} 太长")
        if "pattern" in spec:
            require(re.match(spec["pattern"], obj) and ("$" not in spec["pattern"] or re.fullmatch(spec["pattern"], obj)),
                    f"{path} 格式无效")
        require(len(obj) >= spec.get("minLength", 0), f"{path} 不能为空")


def canonical(value):
    return unicodedata.normalize("NFC", value)


def no_conflicts(m, peers, root):
    known = decode((REF / "reserved.json").read_bytes())
    ids = set(known["builtins"])
    actions = set(known["reservedActions"])
    for names in known["builtins"].values():
        actions.update(names)
    for folder in peers:
        require(folder.is_dir(), f"找不到对照目录 · {folder}")
        for peer in folder.glob("*.dropplugin"):
            if peer.is_symlink() or not peer.is_dir() or peer.resolve() == root.resolve():
                continue
            other = read_manifest(peer / "manifest.json")
            require(isinstance(other, dict) and isinstance(other.get("id"), str)
                    and isinstance(other.get("actions"), list), f"请检查对照清单 · {peer}")
            ids.add(canonical(other["id"]))
            for a in other["actions"]:
                require(isinstance(a, dict) and isinstance(a.get("id"), str), f"对照动作无效 · {peer}")
                actions.add(canonical(a["id"]))
    require(canonical(m["id"]) not in ids, f"插件 ID 冲突 · {m['id']}")
    for action in m["actions"]:
        name = canonical(action["id"])
        require(name not in actions, f"动作 ID 重复或保留 · {name}")
        actions.add(name)


def check(root, peers=()):
    require(root.suffix == ".dropplugin" and not root.is_symlink() and root.is_dir(),
            "请选择实际的 .dropplugin 目录")
    size, entries = 0, []
    def visit(folder, depth):
        nonlocal size
        require(depth < 16, "目录嵌套超过 15 层")
        for p in sorted(folder.iterdir()):
            info = p.lstat()
            require(not stat.S_ISLNK(info.st_mode), f"不允许符号链接 · {p}")
            if p.name == ".DS_Store":
                continue
            entries.append(p)
            require(len(entries) <= 1024, "插件超过 1024 个条目")
            if stat.S_ISDIR(info.st_mode):
                visit(p, depth+1)
            else:
                require(stat.S_ISREG(info.st_mode), f"非普通文件 · {p}")
                size += info.st_size
                require(size <= 64*1024*1024, "插件超过 64 MiB")
    visit(root, 0)
    m = read_manifest(root / "manifest.json")
    structure(m, decode((REF / "manifest.schema.json").read_bytes()))
    entry = m["entry"]
    require("\0" not in entry and all(x not in ("", ".", "..", ".DS_Store")
            for x in entry.split("/")), "entry 必须是包内相对路径")
    exe = root / entry
    require(exe.is_file() and os.access(exe, os.X_OK), f"入口不存在或不可执行 · {entry}")
    no_conflicts(m, peers, root)
    for action in m["actions"]:
        match = action["match"]
        maximum = match.get("maxCount")
        require(maximum is None or maximum >= (match.get("minCount") or 1),
                f"{action['id']} 的 maxCount 小于 minCount")
        fields = action.get("paramsUI") or []
        require(len({canonical(f["key"]) for f in fields}) == len(fields), "参数 key 重复")
        require(sum(f["type"] == "reorder_list" for f in fields) <= 1, "一个动作最多一个排序列表")
        if any(x.startswith(".") or x.startswith("*") for x in match.get("extensions") or []):
            print("提示 · 扩展名应写 txt 这类裸后缀", file=sys.stderr)
        for f in fields:
            values = f.get("options") or []
            if f["type"] == "select" and ("" in values or len(set(values)) != len(values)):
                print(f"提示 · {f['key']} 的选项有重复或空值", file=sys.stderr)
    review_static(m, entries)
    return m, entries


def create(args):
    target = args.plugin
    require(target.suffix == ".dropplugin", "新目录应以 .dropplugin 结尾")
    template_root = ROOT / "assets" / TEMPLATES[args.template]
    m, _ = check(template_root)
    original = m["actions"][0]["id"]
    m.update(id=args.id, name=args.name)
    m["actions"][0].update(id=args.action, title=args.title)
    structure(m, decode((REF / "manifest.schema.json").read_bytes()))
    no_conflicts(m, (), target)
    review_static(m, [])
    template = (template_root / m["entry"]).read_text(encoding="utf-8")
    source = template.replace(json.dumps(original), json.dumps(args.action, ensure_ascii=False))
    compile(source, m["entry"], "exec")
    target.mkdir(parents=True, exist_ok=False)
    (target / "manifest.json").write_text(json.dumps(m, ensure_ascii=False, indent=2)+"\n", encoding="utf-8")
    entry = target / m["entry"]
    entry.parent.mkdir()
    entry.write_text(source, encoding="utf-8")
    entry.chmod(0o755)
    print("已创建离线示例 · "+template_root.name+"。请同步调整清单及入口。")


def pack(root, entries, out):
    require(out.suffix == ".zip" and root.resolve() not in out.resolve().parents,
            "请指定包外的 .zip 路径")
    out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out, "x", compression=zipfile.ZIP_DEFLATED) as z:
        for item in entries:
            z.write(item, (Path(root.name) / item.relative_to(root)).as_posix())
    print(f"已打包 · {out}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    init = sub.add_parser("init", help="从可运行范例创建插件")
    init.add_argument("plugin", type=Path)
    init.add_argument("--template", choices=sorted(TEMPLATES), default="pack")
    for name in ("id", "name", "action", "title"):
        init.add_argument("--"+name, required=True)
    for name in ("check", "pack"):
        cmd = sub.add_parser(name)
        cmd.add_argument("plugin", type=Path)
        cmd.add_argument("--peers", type=Path, action="append", default=[],
                         help="对照其他插件所在的父目录，可重复")
        if name == "pack":
            cmd.add_argument("archive", type=Path)
    args = parser.parse_args()
    if args.command == "init":
        create(args)
    m, entries = check(args.plugin, getattr(args, "peers", []))
    print(f"静态检查通过 · {m['id']} · {len(m['actions'])} 个动作")
    print("仍需审核真实用途、源码、依赖和产物。静态检查无法证明内容保真或没有网络代码。")
    if args.command == "pack":
        pack(args.plugin, entries, args.archive)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, RecursionError, zipfile.BadZipFile) as exc:
        sys.exit(f"检查失败 · {exc}")
