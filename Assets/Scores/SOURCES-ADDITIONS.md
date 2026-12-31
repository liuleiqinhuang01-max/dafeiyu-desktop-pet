# 公版钢琴曲库补充（8首）

本次新增底本均为1866–1907年的明确公版乐谱，出版距今超过95年；[Mutopia](https://www.mutopiaproject.org/) 作品页均标明 Public Domain，并与同页 LilyPond 数字转录、由该转录生成的 MIDI 对应核验。详见 [Mutopia 许可说明](https://www.mutopiaproject.org/legal.html)。不是现代商业录音/改编，没有抓取声轨。整曲/完整独立乐章均 excerpt=false。

MIDI 仅作为乐谱转录的音符事件来源，保留所有实际事件音高、时值与反复（如谱源已展开），保留有谱源的速度变化；除明确说明的 BWV850 演奏速度外，不改变时序。力度使用本机已有钢琴采样适配方法；手指仍由现有自动指法推断，不伪造左右手标注。踏板、装饰音和表情记号受数字转录限制。

| 乐曲及谱源 | 作曲者与编号 | 谱源版次 | 数字谱维护者 | 时长 | 音符 | 处理说明 |
| --- | --- | --- | --- | ---: | ---: | --- |
| [D 大调前奏曲](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=1496) | 巴赫 BWV 850 | Breitkopf & Härtel, 1866 | Itay Perl | 1:21 | 718 | 全曲；原 MIDI 未指定演奏速度（默认每分钟60个四分音符），本次采用每分钟104拍。 |
| [E 大调前奏曲](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=1791) | 巴赫 BWV 854 | Breitkopf & Hartel, 1866 | 未署名 | 1:26 | 423 | 全曲；核对数字谱同时含 right 与 left 两个谱表；谱页未列维护者。 |
| [E 小调前奏曲](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=545) | 巴赫 BWV 855 | Breitkopf & Hartel, 1866 | Davide Castellone | 1:58 | 1143 | 全曲；保留前慢后快的两段速度。 |
| [悲怆奏鸣曲第二乐章](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=295) | 贝多芬 Op. 13, II | Berners, 1908 (edited by A. Winterberger); Peters, 1910 | Chris Sawer | 4:03 | 1629 | 完整第二乐章（非整部奏鸣曲）；采用数字谱速度，保留双方声部。 |
| [第一阿拉伯风格曲](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=1777) | 德彪西 L. 66 No. 1 | Durand et Fils (1904) | Keith OHara | 2:56 | 1448 | 完整单曲；数字谱 MIDI 去除原力度轨，本次调配钢琴力度，保留其音高与时值。 |
| [心满意足](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=372) | 舒曼 Op. 15 No. 5 | Leichte Stucke, 1900 | Ying-Chun Liu | 0:35 | 402 | 《童年情景》完整第5首。 |
| [奥丝之死](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=246) | 格里格 Op. 46 No. 2 | Kunkel Brothers 1891 - Kunkel's Musical Review, May 1893 | Deborah Lowrey | 3:36 | 746 | 《培尔·金特》完整钢琴单曲；根据1891版、1893再版数字转录；保留相对力度，未补译转录省略的表情与踏板记号。 |
| [探照灯拉格](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=275) | 乔普林 Search-Light Rag | Reproduction of original edition (1907) | Chris Sawer | 4:29 | 2602 | 完整单曲；采用数字谱本身已展开的反复与替代结尾（unfoldRepeats），不重复展开。 |

## 逐曲来源校验

- bach850: [LilyPond 原谱](https://www.mutopiaproject.org/ftp/BachJS/BWV850/bwv850a/bwv850a-lys.zip) SHA-256 `b1c212dd90b9e4664c05622fff7c88570f592d543f0bad72400f4231d358317b`; [数字谱 MIDI](https://www.mutopiaproject.org/ftp/BachJS/BWV850/bwv850a/bwv850a.mid) SHA-256 `a4c490e1084ea223ebd03e149eeb677884188696509d8699cc9bc575a5071b39`; JSON SHA-256 `6cbb887afe7dc25161a45241b30ce53faa45b7bd7fc43bfe93660802b025ab30`。
- bach854: [LilyPond 原谱](https://www.mutopiaproject.org/ftp/BachJS/BWV854/BWV854_Praeludium_IX_rh/BWV854_Praeludium_IX_rh.ly) SHA-256 `a139fb1441d5ffa690bac65404bde847955c0368dddcf9b88fddd3fe8cab3328`; [数字谱 MIDI](https://www.mutopiaproject.org/ftp/BachJS/BWV854/BWV854_Praeludium_IX_rh/BWV854_Praeludium_IX_rh.mid) SHA-256 `5839ee65989e0ea4165c703b79f5f5fc64c0199b172322d6e1379ef75671f0f8`; JSON SHA-256 `c53ce1a357553b8a425ae2126a3c777c2b69e824f0bb8c12fd1709fd9185314b`。
- bach855: [LilyPond 原谱](https://www.mutopiaproject.org/ftp/BachJS/BWV855/bwv855a/bwv855a.ly) SHA-256 `8002c0ca90c92c60e1acd8afe817b807261ac76368410d46fd5327c3f430d5d0`; [数字谱 MIDI](https://www.mutopiaproject.org/ftp/BachJS/BWV855/bwv855a/bwv855a.mid) SHA-256 `f8c5b689e57bc4a93fa0ee66c4d152335d4218eb3529dad2c63c0581864d963e`; JSON SHA-256 `d3305d79eb8cfe20d91b7add995a5bfc6e06eb67b55ee2de0859043cd19a2a24`。
- pathetique2: [LilyPond 原谱](https://www.mutopiaproject.org/ftp/BeethovenLv/O13/pathetique-2/pathetique-2.ly) SHA-256 `7d7c233230bc558d6275119b1ca9af1b4f5ebe762e29855698fc1e08032acc7a`; [数字谱 MIDI](https://www.mutopiaproject.org/ftp/BeethovenLv/O13/pathetique-2/pathetique-2.mid) SHA-256 `92c685ca98001473bcc21fa98110cc125ab489c1bf49be185e062d204a268492`; JSON SHA-256 `a18b502120865dae60ced0c7b4901b6fd24c9b2905fb6956c1a02eb9e90f629d`。
- arabesque1: [LilyPond 原谱](https://www.mutopiaproject.org/ftp/DebussyC/L66/debussy_Arabesque_1/debussy_Arabesque_1.ly) SHA-256 `b3ddf344b94e48f90e9a4337f597463c9740249590538c7c3ab64803a9f09e69`; [数字谱 MIDI](https://www.mutopiaproject.org/ftp/DebussyC/L66/debussy_Arabesque_1/debussy_Arabesque_1.mid) SHA-256 `6732dc10799ec0af47d19d9095562d0671864a750129e0279901def169a34757`; JSON SHA-256 `00ae30504779fec36175bd7507823fc0a38f4714034569e1fe673a465ffffa34`。
- kinderszenen5: [LilyPond 原谱](https://www.mutopiaproject.org/ftp/SchumannR/O15/SchumannOp15No05/SchumannOp15No05.ly) SHA-256 `22efdd590ef7125f1ed24ffd445b78f494933655cd86f9e8d66f9401c74c2578`; [数字谱 MIDI](https://www.mutopiaproject.org/ftp/SchumannR/O15/SchumannOp15No05/SchumannOp15No05.mid) SHA-256 `e2759b2fad61078694c74250fdb4032aa9d6ab624c3c0b0d53d2a1172119b1df`; JSON SHA-256 `40dc770f8de404da54f247badc7eb4cc3db532914e1bf6bb3f2f853e5d884e77`。
- ases: [LilyPond 原谱](https://www.mutopiaproject.org/ftp/GriegE/O46/02-lamortdase/02-lamortdase.ly) SHA-256 `097d51ca2264a32d3d22d90f1faaaf27fd932cf3116fbf9923f452556a17f90b`; [数字谱 MIDI](https://www.mutopiaproject.org/ftp/GriegE/O46/02-lamortdase/02-lamortdase.mid) SHA-256 `eb0b5f5b76894fe4140f4ab98616472db87e9501827bc92fec144c6253e8375f`; JSON SHA-256 `9bb0e3d157f12e378c7d960c3677020db9484d6ffb11d6665699245ec554b249`。
- searchlight: [LilyPond 原谱](https://www.mutopiaproject.org/ftp/JoplinS/search/search.ly) SHA-256 `ba28ff0327e5599450ad70e12d6361f14d44db67e0c59eb06cb1eedb7d6f5eed`; [数字谱 MIDI](https://www.mutopiaproject.org/ftp/JoplinS/search/search.mid) SHA-256 `d85746cb6bfe9c5ec3a8cbdecc0c1ab854c2af9f38a5fb5aafb48f140bca8b26`; JSON SHA-256 `d309ebf0a115ab4216824b31f7d69df7751fd4c4a8ffb07bc74c4e7a8949fde9`。

保留旧22首的 JSON 与原 SOURCES.md 不变；新来源以此独立清单补充。只使用上述已核对八首，不采用另三个反复或回跳尚未核清的候选。
