# 大肥鱼 · Dafeiyu Desktop Music Companion 🐳

产品版本 6.7（Mac 与 Windows 共用 `VERSION`，MCP 协议及桥接实现版本独立）。

独立社区创作，非 DeepSeek 官方产品。原创代码公开阅读、修改和分享，限个人非商业使用（source-available，不是允许商业使用的 OSI 开源许可）。素材及第三方依赖遵守各自许可。

## 能做什么

macOS：置顶桌宠、30首公版钢琴曲、当前实际触键驱动亮键、边缘藏身与空闲安全游走、随机连续演出、导入且收藏私有曲谱、MCP 控制。可选 Fishy 离线说话；Seed-VC 神经歌声需预生成，复唱按声线和谱面缓存。

Windows（6.7 源码预览版）：鲸鱼娘立绘、边缘藏身与空闲避障游走、系统 MIDI 钢琴、随机演出、v3 私谱、命名管道 MCP、Fishy 说话候选。歌声、哼唱与系统音频跟弹还没有移植完成；Windows 真机与推理播放未验，不能视为 Mac 同等功能。

## 下载与启动

从 GitHub Code → Download ZIP 下载源码，或克隆仓库。Releases 是否提供对应系统构建，以实际附件为准。

- Mac：安装 Xcode Command Line Tools，根目录执行 bash build.sh 后打开 outputs/鲸鱼娘钢琴6.7-MCP/鲸鱼娘钢琴.app。首次待机，不自动录音。右键点歌与演出、演奏设置、语音与 AI、外观与位置。
- Windows：下载 Windows-source-preview ZIP（Python 3.12），按 [Windows 使用说明](Windows/README.md) 启动源码候选，或在 Windows 本机运行 PowerShell 打包脚本；不提供未经真机验证的 EXE。
- 可选音色：[安装或检查歌声能力](Installer/README.md)，Apple Silicon 可选择安装 Fishy 与 Seed-VC 权重，校验固定版本并复用已有文件。主程序不含约3.5GB模型环境。可选两款 Fishy 说话包、哼唱采样、Seed-VC 歌声分别判断；公开新用户可明确选择安装独立 Fishy V2 实验性短谱歌声（两声线各一条原创短练习通过客观门槛；仍未正式验收），不使用旧私人引导、不悄悄替换声线。首次选择安装或启用本机控制时，仅在固定的当前用户 Application Support 运行目录物化经校验的辅助脚本。模型下载需明确接受许可。仅用户主动配置在线模型或云端转写时可能产生费用。

## 本机 MCP

macOS 根目录运行 bash DafeiyuMCP/build.sh，右键语音与 AI → 允许本机 MCP 控制，[MCP说明](DafeiyuMCP/README.md)。Windows 使用其对应适配器。仅本机受限控制，无默认公网端口。可传入自有、授权或公版结构化曲谱，私谱不随项目及安装包分发。无私谱、录音、个人密钥、模型权重或本机缓存公开。

## 验证

Mac 30首公版曲库及互动/MCP回归已在开发机通过，6.5 已实测神经歌声和Fishy朗读；6.7 加入屏幕边缘藏身、低频探头、独立有腿Q版走跑和同屏有界多段绕障寻路（只读取窗口几何；元数据不可用时不主动游走，不保存窗口内容），以及琴键接触高亮修复。Windows 35项源码测试通过，平台真机与完整功能对齐仍待验。当前为6.7源码可用预览；Mac本机构建与Windows跨平台源码回归不等于全平台真机验收。

[源码许可](LICENSE) · [第三方署名](THIRD_PARTY_NOTICES.md) · [初始乐谱来源](Assets/Scores/SOURCES.md) · [新增谱源](Assets/Scores/SOURCES-ADDITIONS.md)

[详细安装与使用教程](TUTORIAL.md) · [6.7 发行核对与限制](RELEASE-6.7.md)

Windows CI 模板仅供手动 workflow_dispatch，不因源码发布自动运行。
