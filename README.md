# DropForge

**把文件拖到 Mac 屏幕顶部，选择操作，再把结果拖走。**

DropForge 是一款用 Swift、SwiftUI 和 AppKit 编写的 macOS 菜单栏工具。它会根据文件类型和数量列出可用操作，处理完成后可以用空格预览、在访达中定位，或直接将结果拖入其他应用。点开菜单中的最近任务，可以再次查看该次处理结果。

*A macOS menu bar utility for converting files, packaging archives and dragging the results into other apps.*

**0.4.4** · Apple Silicon · macOS 26+ · Swift 6 · [MITNC-1.0](LICENSE)

[使用指南](USAGE.md) · [插件开发](PLUGINS.md) · [隐私说明](PRIVACY.md) · [贡献指南](CONTRIBUTING.md) · [安全报告](SECURITY.md)

## 可以做什么

| 拖入 | 可用操作 |
|---|---|
| PDF | 拆分、合并，导出长图或图片型 PPTX |
| 图片 | 转 JPG、WebP、TIF，移除背景或缩小尺寸 |
| Word、Markdown | 导出 PDF、长图或文档格式，具体操作取决于输入 |
| 压缩包 | 解压、临时浏览，按需输入密码 |
| 普通文件 | 打包成 7z 或 TAR，拷贝路径、隔空投送，单文件可只读查看十六进制 |

附带两个可选的外部插件示例，分别用于 [MP3 转 WAV 或 Ogg Opus](Examples/AudioConvert.dropplugin) 和 [ZIP 打包](Examples/ZipPack.dropplugin)。它们需要本机可用的 Python 3。安装方法见[插件指南第 6 节](PLUGINS.md)。

## 从源码运行

使用带有 macOS 26 或更高版本 SDK、支持 Swift 工具链 6.2 的完整 Xcode。默认位置为 `/Applications/Xcode.app`，自定义位置可设置 `DEVELOPER_DIR`。在仓库根目录运行下列命令。

```bash
./build.sh test
DROP_FORGE_FETCH=1 ./build.sh
open .build/DropForge.app
```

第一条命令运行核心测试，无需下载转换工具。第二条命令允许构建脚本从 [7-Zip 上游](https://github.com/ip7z/7zip) 和 WebP 官方分发站获取两个固定版本的工具。脚本检查压缩包和解出的程序的 SHA-256，生成图标、编译并在本地签名。之后可直接运行 `./build.sh`。应用及工具缓存均位于被忽略的 `.build/`。

**离线构建**　从[依赖清单](Vendor/NOTICE.txt)获取原始压缩包，保留文件名 `7z2606-mac.tar.xz` 和 `libwebp-1.6.0-mac-arm64.tar.gz`。将 `DROP_FORGE_ARCHIVES` 指向装有这两个文件的目录，然后运行 `./build.sh`。校验不通过时请重新获取对应版本。

这是本地开发构建，未进行 Apple 公证。调试前请退出其他使用相同应用标识的版本。直接运行 Swift Package 可执行文件会缺少应用包资源。

## 第一次使用

1. 点击菜单栏的向下箭头，选择文件，或将文件拖到屏幕顶部的接收区。
2. 选择操作。最多同时处理两项任务，其余任务排队。可以隐藏进度面板，稍后从菜单栏返回。
3. 在「处理结果」中按空格预览，或直接拖出文件。默认写入源目录，来源目录不同时写入桌面，重名时自动编号。

文档转换受本地字体和可用软件影响。Word、Pages 和 Pandoc 均为可选工具。图片型 PPTX 的每页是一张图片。外部插件依赖系统沙盒，沙盒不可用时停止执行。兼容性目标为 macOS 26 及以上，尚未覆盖所有系统版本和文档组合。

## 插件与隐私

导入和信任外部插件都不会授予联网权限。插件入口和子进程禁止直接联网。需要下载运行资源或向外部服务发送文件时，由 DropForge 在传输前显示具体用途与地址。资源通过校验后可复用，外发文件每批重新确认。可在「偏好设置 → 允许插件申请联网」关闭申请。

外部插件仅限格式转换、打包和解包。阅读 [清单与通信协议](PLUGINS.md) 后，可使用[开发工具和 Agent Skill](Tools/dropforge-plugin-dev/SKILL.md)。该目录按需使用，不会随应用自动安装。

## 代码结构

| 位置 | 职责 |
|---|---|
| [Sources/DropForge](Sources/DropForge) | 菜单栏、拖入面板、任务调度、授权与结果展示 |
| [Sources/ForgeCore](Sources/ForgeCore) | 文件发布、插件注册、沙盒策略和受控传输 |
| [Sources/ForgeWorker](Sources/ForgeWorker) | 内置转换和归档任务 |
| [Plugins](Plugins) / [Examples](Examples) | 内置动作清单与独立外部插件示例 |
| [Tests](Tests) | 文件安全、路由、归档和模拟联网测试 |
| [Scripts](Scripts) | 图标绘制、依赖准备和提交前检查 |

## 许可与分发

从 0.4.4 起，DropForge 自有代码、文档、示例插件和插件开发 Skill 采用 [MIT + NO CLAUDE License（MITNC-1.0）](LICENSE)，标识为 `LicenseRef-MITNC-1.0`。[v0.4.3](https://github.com/ha0YanG/DropForge/blob/v0.4.3/LICENSE) 已按 MIT 授予的权利继续有效。

[许可证第 2 条](LICENSE) 排除了 Anthropic, PBC、其关联方及条款所列的其他主体。其他使用者可按条款使用、修改、商用和再分发。分发时须保留版权和许可声明，并确保第 2 条继续适用于再分发、再许可和衍生作品。因存在主体限制，本项目属于源码可用（source-available）项目，不符合 OSI 的开源定义。具体范围以[许可全文](LICENSE)为准。

第三方资源及独立工具各自保留原许可，详见 [NOTICE](Vendor/NOTICE.txt)。仓库没有打包 7zz、cwebp 或预编译应用。

如需公开分发编译好的应用，请单独核对 7-Zip 的 LGPL、unRAR 限制及其他组件条款，安排相应源码的提供方式，并保留各项许可。开发者签名和公证可能公开签名人信息，详见[发布注意事项](CONTRIBUTING.md)。
