# 大肥鱼 6.2 语音唤醒、对话与弹唱 API

## 第一次设置

打开 [6.2 本机试听版](构建/鲸鱼娘钢琴_6.2.app)，右键选「跟大肥鱼说话」→「语音唤醒与 API 设置…」。

1. 填写 OpenAI 兼容的 HTTPS 地址、平台模型名和对应密钥。也可选 DeepSeek 官方预设。根地址自动补全到对话地址，以 `/v1` 结尾的地址补 `/chat/completions`，完整路径按填写内容使用。保存前看下方实际地址。密钥保存在系统钥匙串，按原填写地址和模型绑定，换平台需填写相应密钥。保存不会试连。
2. 自定义服务的转写模型留空时，Mac 在本机转写。选用云端转写前请核对服务是否提供同一地址前缀下的 `/audio/transcriptions`。DeepSeek 官方对话预设使用其官方转写服务。选「仅使用本机指令」可全程离线，离线指令不调用模型写唱谱。
3. 选「保存并开启唤醒」，首次按系统提示授权。开启后持续在本机监听唤醒词，并启用本机控制。喊「大肥鱼」，等她提示「我在听」再说「即兴给我唱两句」，停顿后自动发送。无需打开对话窗口。附近人声可能误触发，云端请求可能计费。
4. 取消右键菜单中的唤醒勾选可关闭。说话、弹唱、跟弹和休眠期间暂停唤醒，纯钢琴独奏期间仍可用。已提交的请求不能撤回。MCP 或本机 HTTP 客户端不能打开麦克风或触发付费模型请求。

- 选「鱼鱼酱」或「鱼鱼姐」，点「试听当前说话音色」。默认鱼鱼酱。说话和演奏互斥，朗读时可点「停止说话」。[Fishy 说明](../Fishy/README.md)列出校验、依赖、限制和来源。两款离线模型仅供个人非商业使用，权重留在本机。哼唱和 yu01 弹唱继续使用原有音色。

## 输入和返回约定

唤醒检测使用 macOS 本机中文语音识别。选择云端转写时只将唤醒后的短录音发往预览中的识别服务。转写文字、动作约定和内置曲目 ID 与标题发给所选对话模型。默认不传历史对话；单独授权且使用同一 Kimi API 配置时，仅传最多两轮、五分钟内的普通聊天文字，不保存到磁盘，切换配置或锁屏清空。不会自动上传私有谱面、系统声音、播放 ID 或本机路径。模型请求拒绝重定向，不自动重试。DeepSeek 官方使用[语音识别](https://api-docs.deepseek.com/zh-cn/guides/asr/)和[对话](https://api-docs.deepseek.com/zh-cn/api/create-chat-completion/)接口。兼容服务收到 `model`、`messages` 和 `stream=false`。

桌宠先读本机 `GET /v1/dialogue`，取得 `system`、`schema` 和本机保留的 `playback_id`。系统消息内含动态曲库与 JSON Schema。官方预设启用 JSON 模式。所有服务均须返回一个 JSON 对象，每次只选一个动作。接收一条正常结束的 assistant 消息，拒绝空内容、截断、拒答和工具调用。程序将 `choices[0].message.content` 原样传入本机 `POST /v1/reply` 的字符串字段 `content`。另外两个必填字段为应用生成的 `command_id` 和请求开始时的 `expected_playback_id`，空闲时后者为空串。 应用另将原始用户文本作为本机 `user_text` 提交；音乐回复必须有此依据，模型不能生成此字段。确切结构化原谱文本直接在本机校验，不交给对话模型。模型无法选择命令 ID、密钥、上传目标或执行任意指令。

| 返回的 JSON 对象 | 本机行为 |
| --- | --- |
| `{"version":1,"action":"chat","text":"我在呀，想听什么？"}` | 展示并由 Fishy 朗读，最多 120 字单行中文。音乐忙碌时只显示文字 |
| `{"version":1,"action":"lookup","query":"曲名"}` | 模型可请求查询当前用户原话中的曲名；本机严格校验后向公开乐谱目录发送一次仅含曲名的请求，返回未核实的候选书目，绝不执行乐谱 |
| `{"version":1,"action":"song","song_id":"canon"}` | 用准确 ID 直接调用本机已有版本 |
| `{"version":1,"action":"score","score":谱面对象}` | 仅明确原创短练习或用户实际提供原谱，按 generation 返回 v3，来源与结构校验后演奏 |
| `{"version":1,"action":"sing","score":带词谱对象}` | Seed-VC 按通过来源校验的 v1 或 v2 唱谱预生成歌声，再经 MCP 排队弹唱 |
| `{"version":1,"action":"skip"}` | 播放 ID 仍匹配才跳到下一首 |
| `{"version":1,"action":"stop"}` | 播放 ID 仍匹配才停止并清空待播 |

曲单仅供参考 ID。已核对内置作品直接按 ID 点播；曲库外必须由用户提供确切且有权本机使用的原谱或来源明确且出版至少 95 年的公版原谱，不能仅凭歌名、年龄声称或来源摘要猜谱、补缺或抓取受保护音乐。仅明确请求原创短练习可使用模型生成谱，接收端强制标记“原创短练习”，钢琴最多 60 秒、256 个音符，弹唱最多 24 秒、16 小节、96 项，并拒绝仿作或作品命名指令。私有谱通过本机原样导入；若对话文本是确切结构化 JSON，则本机校验完全相等后演奏，不上传私谱。联网查谱目前仅接入[Internet Archive 官方高级书目检索 API](https://archive.org/advancedsearch.php)，仅限定年代的纸质乐谱主题和文本记录、请求 title/year/identifier/mediatype 四个字段，不下载谱面、录音或歌词，不发送所选模型密钥；年代、书目只是候选，不代表公版版本已核实。收到陌生 ID、书目或链接不会演奏，确切原谱仍需导入。Kimi Code 会员 API 和 Kimi 开放平台密钥不可混用；当前沿用用户已选模型来判断查询意图，不假定其原生搜索接口可用。接收端拒绝重复键、未知字段、非法动作和坏谱，保留播放 ID 校验。`/v1/command` 和 `/v1/generate` 是独立的离线路径。

## 让大肥鱼唱歌

[完整提示词及格式快照](发给模型的系统提示词.txt)来自按候选代码和公开曲库生成的本机契约快照（非私人运行状态）。外层协议版本保持 1。下面是唱一个测试音的模型回复示例。

```json
{
  "version": 1,
  "action": "sing",
  "score": {
    "version": 2,
    "key": "C",
    "meter": "4/4",
    "bpm": 96,
    "bars": [[{"midi": 64, "ticks": 60, "lyric": "啊", "breath": true}]]
  }
}
```

- 模型提供词、音高与时值。每拍 24 ticks，每个唱字对应一个汉字，空字符串延音。v2 允许器乐段和叠唱。细节见[唱谱契约](弹唱.md)。模型不得填来源摘要，接收端自动补入。内置钢琴曲本身没有唱词或人声轨。
- 桌宠接收模型回复时走 `POST /v1/reply`。直接发谱用 `POST /v1/sing`，请求体为外层 `score` 字段和可选的 `command_id`、`expected_playback_id`，不用传 `action`。外部客户端用 `GET /v1/score-schema` 的 `singing` 核对格式。纯钢琴继续用 `generation`。
- 导入后最多同步等候约 4 秒。若回执 `preparing=true`，本机继续准备至首段可播，无需再次提交。最长等待 180 秒。通过 `GET /v1/status` 的 `singing` 查最近一次弹唱状态，或用 `import_id` 查导入、`command_id` 查入队后的演奏。`accepted` 表示已接收，`queued` 表示正在排队，`completed` 表示自然结束。
- 同一命令 ID 的相同请求在近期记录内只执行一次。换曲、停止、合成失败或超时后不会补播过期请求。最多同时准备一份唱谱。三份临时谱槽已满时，只尝试释放由当前弹唱接口创建、没有在播或排队的最早一份缓存。若被其他客户端的谱面占满，接口会返回容量错误。

## 连接和关闭

个人版在「允许本机 MCP 控制」开启时随桌宠启动本机 API。关闭后撤销接口。API 依赖项目目录、系统 Python 3、已构建的 MCP 服务和本机 Fishy 环境。三音色版可用 MCP 双手谱，未内置本机 API、Fishy 或 yu01 依赖。

HTTP 仅经过同一 macOS 用户的 Unix 套接字，目录权限 0700，套接字 0600。没有 TCP 监听端口。可访问同一用户环境的本地程序均可调用受限操作。命令经独立 stdio 服务转发，由桌宠验证和执行。下面命令可在同一个终端中运行，URL 中的 localhost 是 HTTP 主机名，连接走指定套接字。

```sh
sock="$(getconf DARWIN_USER_TEMP_DIR)local.tide.dafeiyu.v1/api.sock"
curl -q --noproxy '*' --unix-socket "$sock" http://localhost/v1/status
curl -q --noproxy '*' --unix-socket "$sock" http://localhost/v1/score-schema
```

仅在本机生成双手钢琴谱，不播放。将路径改为 `/v1/perform` 则生成、入队并返回谱面和回执。空闲时立即演奏。再次点播要用新的命令 ID。

```sh
curl -q --noproxy '*' --unix-socket "$sock" -H 'Content-Type: application/json' \
  -d '{"command_id":"demo-01","prompt":"温柔的三拍子原创短曲","bars":8,"bpm":84}' \
  http://localhost/v1/generate
```

| 方法与路径 | 输入和结果 |
| --- | --- |
| GET /v1/status | 当前状态。说话阶段看 `state.playback` 中的 `synthesizing` 或 `speaking`，口型在 `state.speech.mouth_open`。不回传原文 |
| GET /v1/songs | 内置曲目 ID、标题和时长 |
| GET /v1/score-schema | `score` 与当前 MCP 的 `import_score` 使用相同 JSON Schema，`generation` 是双手钢琴谱格式，`singing` 是弹唱谱格式 |
| POST /v1/command | `{"text":"请即兴弹一段轻快的圆舞曲"}`，仅用于本机模式。已有曲目按曲库点歌，未知的指定曲名需要提供乐谱 |
| POST /v1/generate | `prompt` 必填，`bars` 和 `bpm` 可选。返回 `score`，不改变播放状态 |
| POST /v1/perform | 接受与 generate 相同的创作要求，或 `{"score":谱面对象}`，按谱面版本分派到钢琴独奏或弹唱 |
| POST /v1/sing | 直接提交 `{"score":带词谱对象}`，由桌宠准备人声并接播 |
| POST /v1/model-response | `content` 为已取得的模型 JSON 正文字符串。正文为符合 generation 或 singing 的裸谱面，另需调用方提供真实原始用户文本 `user_text`，进行来源与结构校验后接播。该入口会实际演奏 |
| POST /v1/tools/工具名 | 直接传表中工具的参数。支持 `get_status`、`list_songs`、`speak_text`、`stop_speaking`、`set_speech_voice`、`enqueue_song`、`play_song`、`enqueue_piano`、`import_score`、`enqueue_performance`、`discard_score`、`skip_playback`、`stop_playback`、`remove_queued`、`clear_queue` |

POST 使用 UTF-8 JSON 对象，最大 512 KiB。HTTP 400、422 表示请求不符合要求，409 表示桌宠拒绝了命令，503 表示暂不可用。收到 `ok=true` 时还应看 `phase`。用同一 `command_id`、同一参数重试，或给 `/v1/tools/get_status` 传 `query_id`。开始接收是 `accepted`，排队是 `queued`，只有原操作为 `completed` 才是自然结束。防止误切歌可指定 `expected_playback_id`。详情见[接播、停止和取消](实时控制.md)。操作记录和队列均不跨桌宠重启。

## 给生成端的约定

`GET /v1/score-schema` 的 `generation` 和 `singing` 分别对应钢琴谱和弹唱谱。只返回一个 JSON 对象。模型正文不能包含 Markdown 围栏、命令、外部文件路径、音频、密钥或自行编造的 `source_sha256`。若上游采用 Chat Completions 消息结构，将已获得的 `choices[0].message.content` 字符串放入本机接口的 `content`。DeepSeek 对话走上方的带动作外层结构。

| 字段 | 约束 |
| --- | --- |
| version | 整数 3，双手钢琴 |
| title | 可选，1 到 64 个可显示字符 |
| bpm、ppq | 每分钟 20 到 300 拍，每四分音符 1 到 9600 个 tick，均为整数 |
| length_ticks | 正整数，包含休止，最多 600 秒 |
| notes | 1 到 4096 项，同时最多 32 音，规范化乐谱不超过 384 KiB |
| 每项 at、ticks、midi | 从谱首算的非负整数起点、正整数时长和 21 到 108 的整数音高。起点加时长不能超过全谱长度 |
| 每项 hand、velocity | 建议标注 left 或 right 和 1 到 127 的整数力度。省略时自动分手，默认力度 80 |

相同 `at` 表示和弦。左右手节奏独立，空出时间代表休止。生成的规范源数据按键排序、紧凑 UTF-8 JSON，去除摘要字段后计算 SHA-256，仅为内容完整性指纹，不是版权或谱源证明。已有 v3 谱通过 perform 直接提交时保留其原始来源摘要。[带词 v1/v2 谱](弹唱.md)走 `import_score`，确认 `operation.available` 后使用 `enqueue_performance` 和 `piano_and_voice`。

本地生成器按情绪、节奏和拍号组合原创双手短曲，支持 2 到 32 小节，默认 8 小节。生成时仅使用本机算法和命令 ID 派生的随机种子，不查询外部曲谱和录音。外部文件转换见[双手谱导入](双手钢琴谱.md)。指定曲目应使用已核对的曲库或用户实际提供的谱面。

## 6.2 验证

[带词谱校验](验证6.2/弹唱API/VocalContract.log) 5 项、[队列](验证6.2/弹唱API/SingingQueue.log) 8 项、[本机 API](验证6.2/弹唱API/PetAPI.log) 26 项通过。[本机实播](验证6.2/弹唱API/实播.log)把模拟的 sing 回复交给实际 6.2 桌宠，1.922 秒进入弹唱，35 次观测里 19 次同时有人声、钢琴和口型，单个唱字有有效信号，正常播放完毕。已清除诊断谱。没有用真实云端模型、麦克风或整曲验证本次新增动作。

## 6.1 验证

[唤醒与授权](验证6.1/Wake.log) · [录音与静音截止](验证6.1/Recording.log) · [连续两轮 AppKit 唤醒](验证6.1/handsfree.log) · [密钥绑定和地址](验证6.1/cloud.log) · [动作协议 22 项测试](验证6.1/api.log) · [客户端模拟测试](验证6.1/dialogue.log) · [桌宠本体执行](验证6.1/live.log) · [静音交互回归](验证6.1/interaction.log)

两轮唤醒测试用模拟输入与服务。模拟录音与模型回执经本机 API 交给实际桌宠后，MCP 确认说话和双手测试和弦均自然结束。首次联调一次未收到本机回执，复测成功，[后续连续 20 次读取](验证6.1/read-repeat.log)均成功。未开启真实麦克风、读写真人密钥或调用付费服务。长期识别准确率、误唤醒率和真实云端表现仍需用户环境验收。

## 6.0 实测边界

[本机应用实播](验证6.0/live.log)覆盖鱼鱼酱说话、音量驱动口型、中止合成、生成后演奏、用本机模拟返回值接播、拒绝越界音符和重复请求。没有验证真人听感。[本机设备检查](验证6.0/speech-capability.log)确认支持普通话离线识别且有输入设备。[语音状态测试](验证6.0/listen.log)使用模拟输入。没有代替用户授权或录制麦克风。[配置测试](验证6.0/cloud.log)使用模拟钥匙串，未写入真实密钥。未访问任何云端推理服务。

[Codex Host](验证6.0/codex-host.log) · [HTTP 与中文指令](验证6.0/api-unit.log) · [作曲与谱面限制](验证6.0/composer.log) · [MCP 协议](验证6.0/stdio.log) · [静音交互回归](验证6.0/interaction.log) · [Fishy 双音色测试](../Fishy/tests.log)
