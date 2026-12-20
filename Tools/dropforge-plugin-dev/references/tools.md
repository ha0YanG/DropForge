# 开发工具与验收示例

工具使用 Python 3.9+ 标准库。下例适用于 macOS 的 zsh 或 bash。进入项目的可写工作目录，将 `SKILL` 设为包含本技能 `SKILL.md` 的绝对目录。使用新的工作目录可以避免与上一次产物冲突。

## 1　创建或静态检查

```bash
SKILL="/实际路径/dropforge-plugin-dev"
mkdir -p work/samples outputs
P="$PWD/outputs/Demo.dropplugin"

python3 "$SKILL/scripts/plugin.py" init "$P" \
  --id org.example.demo --template pack --name "ZIP 打包" \
  --action demo_zip --title "打包为 ZIP"

python3 "$SKILL/scripts/plugin.py" check "$P"
```

`init` 创建全新的目录，现有目录不会被覆盖。它只替换标识、插件名和动作标题，默认模板为 ZIP 打包。使用 `--template convert` 可改用 MP3 转 WAV 或 OGG 的本地转码模板。实现其他插件时须同时修改 `manifest.json` 和 `bin/run`。脚本入口要有 shebang 和执行权限，例如 `chmod 755 "$P/bin/run"`。示例依赖 macOS 可用的 `/usr/bin/python3`。

`check` 不运行入口。检查包层级、大小、权限、字段和数量、保留 ID、参数重复等。默认对照内置动作，增加 `--peers "/其他插件父目录"` 可查与其他包的冲突，可重复指定。对照目录只读取直接下属清单。替换已安装的旧版本时，旧包与新包共用 ID 属正常情况，不要同时安装。JSON 重复键、非标准数值等按编写规范从严处理。核对联网声明、地址、用途和明显的直接联网调用，未知清单字段会给出提示。脚本不能证明资源可信、插件行为符合声明或内容保真。

## 2　执行协议测试并回读内容

`probe.py` 会真实运行插件。仅在审阅代码和依赖后对可信插件使用。将测试目录放在插件包之外。脚本把插件、输入样本复制到新建的 `probe-*` 子目录，入口在包副本的入口目录中运行，使用宿主的精简环境，结果留在本次 `out/` 中。不要提供敏感文件。使用与宿主对应的[沙盒规则](offline.sb)并禁止直接联网。沙盒不可用时不会直接执行。

先测试成功分支。

```bash
printf '甲\n\n乙\n' > "work/samples/中文 A.txt"
printf '三\n四' > work/samples/B.TXT
python3 "$SKILL/scripts/probe.py" "$P" "work/samples/中文 A.txt" work/samples/B.TXT \
  --work work/success --allow-run --action demo_zip --param store=false
```

解包后逐项比较字节。下例假设 `work/success` 中只有本次运行。

```bash
python3 - <<'PY'
import zipfile
from pathlib import Path
output, = Path("work/success").glob("probe-*/out/归档.zip")
with zipfile.ZipFile(output) as z:
    assert z.namelist() == ["中文 A.txt", "B.TXT"]
    for name in z.namelist():
        assert z.read(name) == (Path("work/samples")/name).read_bytes()
print("归档内容正确")
PY
```

再用同名成员验证拒绝路径。

```bash
python3 "$SKILL/scripts/probe.py" "$P" work/samples/B.TXT work/samples/B.TXT \
  --work work/failure --allow-run --expect error --expect-code NAME
```

若改用转码模板，应改为传入 MP3 和 `--param format=WAV` 或 `--param 'format=OGG (Opus)'`，用本机播放器或解码器验证结果。

### 联网动作仅做离线模拟

使用[规范 §6](plugin-spec.md)的声明时，用 `--mock-file profile=work/profile.bin` 指定模拟资源，内容需与 SHA-256 相符。用 `--mock-file audio=work/demo.wav` 传入模拟响应，每个输入对应一项并按顺序重复传参。脚本会构造只读 `networkFiles`，不联系真实地址，也不能验证授权弹窗、缓存和服务端行为。未声明的 ID、缺少模拟文件及摘要不符都会导致试跑失败。

| 选项 | 行为 |
|---|---|
| `--action ID` | 多动作时必填，单动作可省略 |
| `--param key=value` | 可多次指定。值为字符串，含空格时给整个参数加引号。排序用命令行样本顺序 |
| `--mock-password` | 固定使用假值 `DropForge-test-only`，同时适用于表单和动态请求。最多模拟 8 次交互。不要通过命令行传密码 |
| `--timeout N` | 默认 30 秒，实际取脚本限制和清单超时的较小值。适合检查挂起场景 |
| `--expect error --expect-code CODE` | 检查入口原始错误码。默认期望 ok，业务失败仍需提供错误码、可读消息和退出码 0 |
| `--work DIR` | 保留每次试跑的副本和产物，便于回读。完成后按项目规则处理测试目录 |
| `--allow-run` | 仅作为脚本的执行开关。它不代表用户授权，也不改变系统信任状态 |

协议测试会检查 taskId、单行消息、结果数量、退出码、声明的产物类型与位置、输出树中的链接和输入副本内容。它通过沙盒调用入口，不能证明宿主 UTI 路由、真实密码验证、系统权限、菜单交互、重名发布和任务取消均正常。宿主验收按[编写规范 §7](plugin-spec.md)执行。

## 3　打包与解压复查

```bash
python3 "$SKILL/scripts/plugin.py" pack "$P" outputs/Demo-1.0.0.zip
mkdir -p work/unpacked
ditto -x -k outputs/Demo-1.0.0.zip work/unpacked
python3 "$SKILL/scripts/plugin.py" check work/unpacked/Demo.dropplugin
test -x work/unpacked/Demo.dropplugin/bin/run
```

打包前会进行静态检查，保留 UNIX 执行位和单一包根。拒绝覆盖已存在的 ZIP。除 `.DS_Store` 外，包内实际内容都会被归档。提交前检查清单中列出的依赖、文件许可、隐藏文件、出口数据和隐私说明。安装只复制解压后的 `.dropplugin`，不复制整个 Skill。
