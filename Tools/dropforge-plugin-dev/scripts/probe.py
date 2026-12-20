#!/usr/bin/env python3
"""Run a reviewed plugin on copied fixtures. Uses the macOS offline sandbox."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import selectors
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import uuid

sys.dont_write_bytecode = True
from plugin import REF, check, decode, require

FAKE = "DropForge-test-only"


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(65536), b""):
            h.update(block)
    return h.digest()


def parameters(fields, raw, inputs, mock):
    values = {}
    known = {f["key"]: f["type"] for f in fields}
    for pair in raw:
        key, sep, value = pair.partition("=")
        require(sep and key in known and key not in values, "参数格式应为清单中的 KEY=VALUE，不能重复")
        require(known[key] not in ("password", "reorder_list"), "密码仅用 --mock-password，排序使用输入次序")
        values[key] = value
    for field in fields:
        key, kind = field["key"], field["type"]
        if kind == "toggle":
            require(values.setdefault(key, "false") in ("true", "false"), "开关只接受 true 或 false")
        if kind == "reorder_list":
            values[key] = "\n".join(inputs)
        if kind == "password" and mock:
            values[key] = FAKE
        value = values.get(key, "")
        require(value or not field.get("required"), f"缺少参数 · {key}")
        if not value:
            continue
        if kind == "number":
            require(math.isfinite(float(value)), "数值必须有限")
        if kind == "select":
            require(value in field["options"], f"无效选项 · {key}")
    return values


def packet(obj):
    return (json.dumps(obj, ensure_ascii=False, allow_nan=False)+"\n").encode()


def exchange(snapshot, exe, job, timeout, mock):
    launcher = "/usr/bin/sandbox-exec"
    require(sys.platform == "darwin" and os.access(launcher, os.X_OK),
            "无法启用 macOS 离线沙盒，拒绝执行")
    rules = (REF / "offline.sb").read_text(encoding="utf-8")
    cmd = [launcher, "-D", "PLUGIN="+str(snapshot.resolve()), "-D", "OUT="+job["outputDir"]]
    cmd.extend(["-D", "INCOMING="+str(snapshot.parent / "incoming")])
    rules += '\n(allow file-read* (subpath (param "INCOMING")))'
    for index, path in enumerate(job["inputs"]):
        name = f"INPUT{index}"
        cmd.extend(["-D", name+"="+path])
        rules += f'\n(allow file-read* (literal (param "{name}")))'
    cmd.extend(["-p", rules, str(exe)])
    process = subprocess.Popen(cmd, cwd=exe.parent, stdin=subprocess.PIPE,
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True,
        env={"LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"})
    task = job["taskId"]
    deadline = time.monotonic() + timeout
    result = None
    queue, buf = packet(job), b""
    calls = 0
    finished = False
    try:
        with selectors.DefaultSelector() as events:
            os.set_blocking(process.stdin.fileno(), False)
            events.register(process.stdin, selectors.EVENT_WRITE)
            events.register(process.stdout, selectors.EVENT_READ)
            eof = False
            while not eof:
                left = deadline - time.monotonic()
                require(left > 0, "通信超时，检查是否等候 stdin 结束或未刷新 stdout")
                for key, _ in events.select(left):
                    if key.fileobj is process.stdin:
                        queue = queue[os.write(process.stdin.fileno(), queue[:4096]):]
                        if not queue:
                            events.unregister(process.stdin)
                        continue
                    chunk = os.read(process.stdout.fileno(), 65536)
                    if not chunk:
                        eof = True
                        break
                    buf += chunk
                    while b"\n" in buf:
                        line, buf = buf.split(b"\n", 1)
                        require(result is None and len(line) <= 4*1024*1024, "result 后有多余输出或消息过大")
                        message = decode(line)
                        require(isinstance(message, dict) and message.get("taskId") == task, "taskId 不一致")
                        kind = message.get("type")
                        for field in ("message","title","inputType","requestId","note","errorCode","errorMessage"):
                            require(message.get(field) is None or isinstance(message[field], str),
                                    f"{field} 应为字符串")
                        require(message.get("retry") is None or type(message["retry"]) is bool,
                                "retry 应为布尔值")
                        value = message.get("percent")
                        require(value is None or type(value) in (int, float) and 0 <= value <= 100,
                                "percent 应是 0 到 100 的数值")
                        if kind == "progress":
                            continue
                        elif kind == "request_input":
                            rid = message.get("requestId")
                            require(mock, "插件请求密码。测试仅支持启用 --mock-password 使用固定假值")
                            require(not queue and rid and message.get("inputType") == "password",
                                    "密码请求缺少 ID、类型不符或有并行请求")
                            calls += 1
                            require(calls <= 8, "模拟交互已达 8 次，检查重试逻辑")
                            queue = packet(dict(type="provide_input", taskId=task, requestId=rid,
                                                cancelled=False, value=FAKE))
                            events.register(process.stdin, selectors.EVENT_WRITE)
                        elif kind == "result":
                            require(not queue, "插件提前结束，仍有未发送的输入")
                            require(message.get("status") in ("ok","error"), "result.status 不合法")
                            result = message
                            process.stdin.close()
                        else:
                            raise ValueError("stdout 出现未知消息")
                    require(len(buf) <= 4*1024*1024, "未换行消息过大")
        code = process.wait(timeout=max(0, deadline-time.monotonic()))
        require(code == 0 and not buf and result is not None, f"退出码 {code}，检查唯一 result 和末尾换行")
        finished = True
        print(f"协议检查通过 · {result['status']} · 交互 {calls} 次")
        return result
    finally:
        if not finished:
            if not process.stdin.closed:
                try:
                    os.write(process.stdin.fileno(), packet(dict(type="cancel", taskId=task)))
                except OSError:
                    pass
            try:
                os.killpg(process.pid, signal.SIGTERM)
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            except ProcessLookupError:
                pass
        process.stdin.close()
        process.stdout.close()
        process.wait()


def verify_outputs(reply, out, behavior):
    require(stat.S_ISDIR(out.lstat().st_mode), "输出根目录已被替换")
    outputs = reply.get("outputs", [])
    require(isinstance(outputs, list), "outputs 必须是数组")
    if reply["status"] == "error":
        require(not outputs, "失败时不要返回产物，外部插件的部分结果会被丢弃")
        require(reply.get("errorCode") and reply.get("errorMessage"), "测试要求提供错误码和可读说明")
        return
    require(outputs, "此模式要求至少一项产物")
    def inspect(path):
        info = path.lstat()
        if stat.S_ISDIR(info.st_mode):
            for child in path.iterdir():
                inspect(child)
            return True
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "输出中有链接或特殊文件")
        return False
    seen = set()
    for entry in outputs:
        require(isinstance(entry, dict) and isinstance(entry.get("path"), str)
                and type(entry.get("isDirectory")) is bool, "outputs 项需要 path 和布尔 isDirectory")
        path = Path(entry["path"])
        require(path.is_absolute() and path.parent == out and path.name not in ("", ".", "..")
                and path not in seen, "产物必须是 outputDir 的非重复直接子项")
        seen.add(path)
        require(inspect(path) == entry["isDirectory"], "isDirectory 与实际类型不符")
    print(f"产物检查通过 · {len(seen)} 项 · {out}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plugin", type=Path)
    parser.add_argument("inputs", nargs="+", type=Path)
    parser.add_argument("--work", type=Path, required=True, help="保留样本副本和结果的工作目录")
    parser.add_argument("--action")
    parser.add_argument("--param", action="append", default=[], metavar="KEY=VALUE")
    parser.add_argument("--expect", choices=["ok","error"], default="ok")
    parser.add_argument("--expect-code")
    parser.add_argument("--mock-file", action="append", default=[], metavar="ID=PATH",
                        help="用本地假文件替代资源或服务回复，按输入顺序提供")
    parser.add_argument("--mock-password", action="store_true", help="仅发送固定假口令")
    parser.add_argument("--timeout", type=int, default=30)
    parser.add_argument("--allow-run", action="store_true", help="已审核并同意在离线沙盒运行本地代码")
    args = parser.parse_args()
    require(args.allow_run, "默认不执行插件。仅对已审核的代码使用 --allow-run")
    require(args.timeout > 0, "测试超时必须为正数")
    m, _ = check(args.plugin)
    actions = [a for a in m["actions"] if not args.action or a["id"] == args.action]
    require(len(actions) == 1, "请用 --action 指定唯一动作 ID")
    action = actions[0]
    match = action["match"]
    require((match.get("minCount") or 1) <= len(args.inputs) <= (match.get("maxCount") or sys.maxsize),
            "输入数量不匹配")
    require(all(p.is_file() and not p.is_symlink() for p in args.inputs), "请提供普通样本文件")
    extensions = {ext.lower() for ext in match.get("extensions") or []}
    if extensions and not match.get("utis"):
        require(all(p.suffix[1:].lower() in extensions for p in args.inputs), "扩展名不匹配")
    if match.get("utis") or len({p.suffix.lower() for p in args.inputs}) > 1:
        print("提示 · 本测试直调入口。UTI 和异类混选是否展示，需在宿主复核")
    root = args.plugin.resolve()
    require(args.work.resolve() != root and root not in args.work.resolve().parents,
            "测试目录必须位于插件包外")
    args.work.mkdir(parents=True, exist_ok=True)
    base = Path(tempfile.mkdtemp(prefix="probe-", dir=str(args.work.resolve())))
    print(f"测试副本 · {base}", flush=True)
    snapshot = base / "Plugin.dropplugin"
    shutil.copytree(root, snapshot, symlinks=True, ignore=shutil.ignore_patterns(".DS_Store"))
    copy_manifest, _ = check(snapshot)
    require(copy_manifest == m, "检查后清单发生变化")
    inputs = []
    before = {}
    for i, source in enumerate(args.inputs):
        path = base / "inputs" / str(i) / source.name
        path.parent.mkdir(parents=True)
        shutil.copyfile(source, path)
        inputs.append(str(path))
        before[path] = digest(path)
    out = base / "out"
    out.mkdir()
    params = parameters(action.get("paramsUI") or [], args.param, inputs, args.mock_password)
    job = dict(type="execute", taskId=str(uuid.uuid4()), actionId=action["id"], inputs=inputs,
               outputDir=str(out), conflictPolicy="auto_number", params=params)
    declarations = {r["id"]: r for r in action.get("networkRequests", [])}
    mocks = {key: [] for key in declarations}
    incoming = base / "incoming"
    incoming.mkdir()
    for arg in args.mock_file:
        key, sep, value = arg.partition("=")
        require(sep and key in declarations, "模拟文件 ID 不匹配")
        source = Path(value)
        require(source.is_file() and not source.is_symlink(), "模拟文件必须是本地普通文件")
        target = incoming / (key+"."+str(len(mocks[key])))
        shutil.copyfile(source, target)
        mocks[key].append(str(target))
    for key, r in declarations.items():
        resource = r["purpose"] == "resource"
        require(len(mocks[key]) == (1 if resource else len(inputs)),
                f"请用 --mock-file {key}=PATH 提供每项本地模拟文件，试跑不会联网")
        if resource:
            require(digest(Path(mocks[key][0])).hex() == r["sha256"], "模拟资源 SHA-256 不符")
    if mocks:
        job["networkFiles"] = mocks
    result = exchange(snapshot, snapshot / m["entry"], job, min(args.timeout, m.get("timeoutSeconds") or 300),
                      args.mock_password)
    require(all(not p.is_symlink() and p.is_file() and digest(p) == h for p,h in before.items()),
            "输入副本被修改或删除")
    verify_outputs(result, out, action["outputBehavior"])
    require(result["status"] == args.expect, f"预期状态为 {args.expect}")
    if args.expect_code:
        require(result.get("errorCode") == args.expect_code, "错误码不符")
    print("测试通过，仍需核对产物内容和宿主菜单行为。")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.TimeoutExpired, RecursionError, OverflowError) as exc:
        sys.exit(f"测试失败 · {exc}")
