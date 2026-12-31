# 大肥鱼 MCP
macOS: 根目录执行 bash DafeiyuMCP/build.sh，运行桌宠，右键语音与 AI → 允许本机 MCP 控制。stdio 配置使用刚构建的 DafeiyuMCP/构建/dafeiyu-mcp 实际路径，由构建脚本提供示例。Windows 运行对应适配器。

工具：get_status/list_songs/list_saved_scores、play_song/enqueue_song/start_random_show/skip_playback/stop_playback、import_score/play_saved_score/delete_saved_score/discard_score。v3 双手谱为绝对 tick；v1/v2 带词谱仅于显式安装的实验性歌声就绪且符合 `singing_limits` 时支持；`singing_experimental` 标示实验状态，超出范围返回 `experimental_score_unsupported`，可改用纯琴。speak_text/stop_speaking/set_speech_voice 使用独立 Fishy 朗读。JSON Schema 由 tools/list 返回。曲谱只保存在本机。MCP 不接收文件路径、任意执行或系统音量命令。仅导入用户有权使用的音乐，不网络搜索歌曲。
