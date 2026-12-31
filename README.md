# 大肥鱼 · Dafeiyu Desktop Music Companion 🐳

产品版本 6.7（Mac 与 Windows 共用 `VERSION`，MCP 协议及桥接实现版本独立）。

独立社区创作，非 DeepSeek 官方产品。原创代码公开阅读、修改和分享，限个人非商业使用（source-available，不是允许商业使用的 OSI 开源许可）。素材及第三方依赖遵守各自许可。

## 能做什么

macOS：置顶桌宠、30首公版钢琴曲、当前实际触键驱动亮键、随机连续演出、导入且收藏私有曲谱、MCP 控制。电脑 CPU 占用可影响模拟心跳、重音和触键，内存占用可影响模拟呼吸、乐句强弱及余响；选择原谱可关闭该表现。可选 Fishy 离线说话；Seed-VC 神经歌声需预生成，复唱按声线和谱面缓存。

Windows（6.7 源码预览版）：鲸鱼娘立绘、系统 MIDI 钢琴、随机演出、v3 私谱、命名管道 MCP、Fishy 说话候选。歌声、哼唱与系统音频跟弹还没有移植完成；Windows 真机与推理播放未验，不能视为 Mac 同等功能。

## 下载与启动

**[进入 6.7 预览版下载页面](https://github.com/liuleiqinhuang01-max/dafeiyu-desktop-pet/releases/tag/v6.7)**。源码也可通过 GitHub Code → Download ZIP 下载。

- macOS 14.2+（Apple Silicon / Intel）：下载 Releases 中的 `Dafeiyu-6.7-macOS-universal-preview.zip`，解压并启动 app。通用双架构构建和本机 ad hoc 签名已验证，但未经 Apple 公证及 Intel 真机验证。首次启动若出现安全提示，请按 macOS 正常系统流程确认。首次待机，不自动录音。右键点歌与演出、演奏设置、语音与 AI。开发者可从源码运行 `bash build.sh`。
- Windows：下载 Windows-source-preview ZIP（Python 3.12），按 [Windows 使用说明](Windows/README.md) 启动源码候选，或在 Windows 本机运行 PowerShell 打包脚本；不提供未经真机验证的 EXE。
- 可选音色：[安装或检查歌声能力](Installer/README.md)，Apple Silicon 可选择安装 Fishy 与 Seed-VC 权重，校验固定版本并复用已有文件。主程序不含约3.5GB模型环境。可选两款 Fishy 说话包、哼唱采样、Seed-VC 歌声分别判断；公开新用户可明确选择安装独立 Fishy V2 实验性短谱歌声（两声线各一条原创短练习通过客观门槛；仍未正式验收），不使用旧私人引导、不悄悄替换声线。首次选择安装或启用本机控制时，仅在固定的当前用户 Application Support 运行目录物化经校验的辅助脚本。模型下载需明确接受许可。仅用户主动配置在线模型或云端转写时可能产生费用。

## 本机 MCP

macOS 根目录运行 bash DafeiyuMCP/build.sh，右键语音与 AI → 允许本机 MCP 控制，[MCP说明](DafeiyuMCP/README.md)。Windows 使用其对应适配器。仅本机受限控制，无默认公网端口。AI 可通过 MCP 直接传入自有、授权或公版结构化曲谱供本机收藏和演奏；扫描版 PDF 需先识谱转换，私谱不随项目及安装包分发。无私谱、录音、个人密钥、模型权重或本机缓存公开。

## 验证

Mac 30首公版曲库及MCP回归已在开发机通过，6.5 已实测神经歌声和Fishy朗读；6.7 修复了琴键接触高亮并增加一些桌面伙伴的小惊喜。系统只读取必要的本机窗口几何，不保存窗口内容；详见发行核对。此轮隔离 interaction-test 尚待复验。Windows 35项源码测试通过，平台真机与完整功能对齐仍待验。当前为6.7源码可用预览；Mac本机构建与Windows跨平台源码回归不等于全平台真机验收。

[源码许可](LICENSE) · [第三方署名](THIRD_PARTY_NOTICES.md) · [初始乐谱来源](Assets/Scores/SOURCES.md) · [新增谱源](Assets/Scores/SOURCES-ADDITIONS.md)

[详细安装与使用教程](TUTORIAL.md) · [6.7 发行核对与限制](RELEASE-6.7.md)

Windows CI 模板在仓库中仅作为[非执行示例](.github/windows-build-workflow.example.yml)提供，完整审查源码附件包含手动工作流。不启用云构建。
