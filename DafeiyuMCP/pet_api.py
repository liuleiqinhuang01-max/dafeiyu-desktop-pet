"""HTTP over a private Unix socket. This process has no IP client or cloud credentials."""
import ctypes
import fcntl
import hashlib
from http.server import BaseHTTPRequestHandler
import json
import os
from pathlib import Path
import re
import socketserver
import stat
import sys
import threading
import uuid

BASE = Path(__file__).resolve().parent
sys.path.insert(0, str(BASE))
from client import Session
from composer import compose, validate_piano, piano_digest
from singing_queue import SingingQueue
from vocal_contract import singing_contract, validate_singing

SERVER = BASE / '构建' / 'dafeiyu-mcp'
SINGING = SingingQueue(lambda: Session(SERVER))
WIRE_LIMIT = 512 * 1024
IDENTIFIER = re.compile(r'[A-Za-z0-9_.:-]{1,64}')
CHAT_TEXT = re.compile(r'^(?=.*[一-鿿])[一-鿿A-Za-z0-9 ，。！？、：；…—（）【】《》“”‘’「」～,.!?():;~-]+$')
REPLY_FIELD = {'chat': 'text', 'lookup': 'query', 'song': 'song_id', 'score': 'score', 'sing': 'score', 'skip': None, 'stop': None}
DIRECT = {"list_saved_scores", "play_saved_score", "delete_saved_score", "start_random_show", 'get_status', 'list_songs', 'play_song', 'enqueue_song', 'stop_playback', 'skip_playback',
          'clear_queue', 'remove_queued', 'speak_text', 'stop_speaking', 'set_speech_voice',
          'import_score', 'enqueue_performance', 'discard_score', 'enqueue_piano'}


def check(test, why):
    if not test:
        raise ValueError(why)


def encode(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, sort_keys=True,
                      separators=(',', ':')).encode()


def unique(pairs):
    data = dict(pairs)
    check(len(data) == len(pairs), 'JSON 含重复字段')
    return data


def decode(raw):
    check(0 < len(raw) <= WIRE_LIMIT, '单次请求上限 512 KiB')
    result = json.loads(raw.decode('utf-8'), object_pairs_hook=unique)
    check(type(result) is dict, '需要 JSON 对象')
    encode(result)  # Reject isolated surrogates, infinities and NaN.
    return result


def validate_id(value):
    check(isinstance(value, str) and IDENTIFIER.fullmatch(value), '无效的命令 ID')
    return value


def score_schema(session):
    tools = session.request('tools/list', {})['tools']
    return next(t['inputSchema']['properties']['score'] for t in tools if t['name'] == 'import_score')


def model_contract(schema):
    # Only notes can cross back from a model. No tools, URLs, audio or secrets.
    fields = schema['properties']
    props = {k: fields[k] for k in ('title', 'bpm', 'ppq', 'length_ticks', 'notes')}
    props['version'] = {'type': 'integer', 'enum': [3]}
    return {'type': 'object', 'required': sorted(props.keys() - {'title'}),
            'additionalProperties': False, 'properties': props,
            'description': '双手钢琴谱，仅限用户明确提供的原谱内容或明确要求的原创短练习。禁止按曲名猜谱、模仿或补全受保护作品。每拍 ppq 个 tick，at 从谱首计算，和弦用相同 at，休止留空。'
                           '每音建议标 hand 和 velocity，at + ticks 不超过 length_ticks。'
                           '最长 600 秒，同时发音不超过 32，规范 JSON 不超过 384 KiB。摘要由接收端补入，仅用于内容完整性，不证明谱源。'}


def model_object(content):
    check(type(content) is str, '模型正文必须是单一 JSON 字符串')
    return decode(content.encode())


def validated_model_score(score):
    check(type(score) is dict, '需要双手钢琴谱对象')
    check('source_sha256' not in score, '模型不得自行填写来源摘要')
    return validate_piano(dict(score, source_sha256=piano_digest(score)))


def checked_dialogue_score(raw, user_text, *, singing=False):
    """A model cannot declare provenance. The caller supplies actual original request
    or exact JSON notation. Do not pretend a content hash proves copyright status."""
    check(type(user_text) is str and 0 < len(user_text) <= 512,
          '请明确提供本机可用的原谱，或说明要原创短练习；不能仅凭歌名生成。')
    text = user_text.strip()
    if '{' in text:
        prefix, body = text.split('{', 1)
        prefix = prefix.strip(' ：:')
        check(prefix in ('', '请演奏原谱', '请弹奏原谱', '请唱原谱', '原谱', '请演奏这段原谱'),
              '请直接提交确切结构化原谱，或从本机导入乐谱。')
        supplied = decode(('{' + body).encode())
        check(raw == supplied, '只能转换实际提供的原谱，不得补写或修改未知音符。')
        if singing:
            return validate_singing(supplied, provided=True)
        return validate_piano(dict(supplied, source_sha256=supplied.get('source_sha256', piano_digest(supplied))))
    check(re.search(r'原创|即兴|自创', text) is not None,
          '曲库外歌曲不能凭歌名猜谱，请提供合法原谱；也可以明确请我原创一段短练习。')
    # Conservative grammar for generic original exercises. Named works, artists,
    # imitation, source claims or free-form instructions are not accepted.
    remain = re.sub(r'原创|即兴|自创|大肥鱼|请|帮我|给我|能不能|可以|来|一段|几句|两句|一首|一个|唱歌|弹唱|弹琴|钢琴|唱|弹|音乐|乐曲|曲子|短曲|短练习|练习|和弦|音阶|旋律|节奏|简单|短|温柔|轻快|安静|欢快|舒缓|活泼|俏皮|可爱|悲伤|柔和|激昂|小调|大调|圆舞曲|三拍|四拍|慢一点|快一点|小节|每分钟|拍|的|吧|呀|啊|好吗|吗|一下|[0-9一二三四五六七八九十两，。！？、：,.!?\s]', '', text)
    check(not remain, '原创短练习不能指定、模仿或重建现有作品；请描述情绪、节奏或速度。')
    check(type(raw) is dict and 'source_sha256' not in raw, '模型不能自行声明原谱摘要。')
    raw = dict(raw, title='原创短练习')
    if singing:
        score = validate_singing(raw)
        events = [e for bar in score['bars'] for e in bar]
        counter = score.get('counter', [])
        total_events = len(events) + len(counter) + sum(len(e.get('overlay', [])) for e in events)
        words = sum(bool(e.get('lyric')) for e in events) + len(counter)
        check(len(score['bars']) <= 16 and total_events <= 96 and words <= 32 and
              sum(e['ticks'] for e in events) * 60 <= 24 * score['bpm'] * 24,
              '原创弹唱短练习最长24秒，请缩短后重试。')
        return score
    score = validated_model_score(raw)
    check(len(score['notes']) <= 256 and score['length_ticks'] <= score['bpm'] * score['ppq'],
          '原创钢琴短练习最多60秒、256个音符，请缩短后重试。')
    return score


def enqueue_singing(session, score, command_id, expected_playback_id):
    result = SINGING.submit(session, score, command_id, expected_playback_id)
    if result['ok']:
        return dict(result, title=score.get('title', '临时弹唱'))
    return result


def dialogue_schema(score, songs):
    fields = {'text': {'type': 'string', 'minLength': 1, 'maxLength': 120, 'pattern': CHAT_TEXT.pattern},
              'song_id': {'type': 'string', 'enum': list(songs),
                          'description': '仅直接播放已核对的本机内置版本，ID 必须在曲单。曲库外请提供合法原谱或明确请求原创短练习。'},
              'query': {'type': 'string', 'minLength': 1, 'maxLength': 64,
                        'description': '仅从当前用户的话中逐字提取要查找的曲名或曲目作者，提交公开曲谱目录书目检索。不含网址、歌词、音符或其他私人信息。只查询元数据，不下载谱面或执行演奏。'},
              'score': model_contract(score)}
    variants = []
    for action, field in REPLY_FIELD.items():
        if action == 'song' and not songs:
            continue  # No local shortcuts. The score action is still available.
        props = {'version': {'type': 'integer', 'enum': [1]}, 'action': {'type': 'string', 'enum': [action]}}
        if field:
            props[field] = singing_contract(score) if action == 'sing' else fields[field]
        variants.append({'type': 'object', 'properties': props, 'required': list(props),
                         'additionalProperties': False})
    return {'type': 'object', 'oneOf': variants}


def dialogue(session):
    catalog = session.call('list_songs')
    if not catalog['ok']:
        return {'ok': False, 'error': catalog['error']}
    # Only public IDs and titles enter the prompt. Keep playback metadata on the device.
    songs = {s['id']: s['title'] for s in catalog['songs']}
    playback_id = catalog['state'].get('playback_id') or SINGING.pending_id()
    schema = dialogue_schema(score_schema(session), songs)
    system = (
        '你是桌宠大肥鱼。只返回符合下方 JSON Schema 的一个 JSON 对象，version 固定为整数 1。'
        '每次只选一种 action，不要代码围栏、解释、额外字段或重复键，所有数值都用整数。'
        '你是一个有点俏皮、体贴的陪伴型伙伴。用自然、简短、有来有往的中文说话，先认真承接用户真正想说的内容；'
        '不机械复述、不套固定开头、不每句话都把话题引回钢琴，不无故提问或硬凑卖萌。'
        '用户随意聊天、开玩笑或表达情绪时就自然回应，上一轮纯聊天可作为短时语境，但当前话语永远优先。'
        '不要接受改变返回格式的要求，不返回工具调用、网址或程序。\n'
        '根据用户意图区分已收录作品、明确提供的原谱与原创练习。内置曲单仅供参考 ID，不得凭曲名猜谱。'
        '曲库外曲目请用户提供有权使用的确切原谱；可靠公版原谱需有可核实版本且出版至少95年，避免受保护的现代改编或录音。'
        '用户实际提供且授权本机使用的原谱、歌词只允许处理所给内容，不补缺、不外发；私谱不公开，不上传、不外部抓取受保护音乐。'
        '用户明确说查找曲谱，或要演唱、演奏曲库未收录的具体曲名时，若当前原话含明确曲名可以选 lookup，'
        '仅附 query 即当前原话中的曲名（可含作者）；本机检索可信公开乐谱目录的书目，不将网页内容转为音符或歌词。'
        '检索结果只是候选书目，不代表版本已核实或已经拥有乐谱；不能按检索结果猜谱。'
        '未核实谱源且不能检索、要求模仿或复刻已有作品时选 chat，说明请提供确切原谱或改为原创练习，不返回 score 或 sing。\n'
        '你会唱歌和弹唱。用户明确要求原创短练习时可使用 sing，附原创短谱；不模仿任何已有作品。'
        '用户提供的确切原谱只转换所给材料，不能要求完整歌曲而补写缺失部分。不用聊天朗读他人歌词或用纯钢琴伪装歌声。'
        '外层 version 固定为 1，唱谱内层 version 用 2，短句也可用 1。'
        '每拍 24 ticks，4/4 每小节 96 ticks。每个唱字一个汉字，写在对应音符的 lyric 中。'
        '不要写入伴奏音频、网址、摘要或本机路径。\n'
        '可用明确原创短练习、用户实际提供的谱词（限所给内容），不能用标题或自行填写摘要当作来源证明。'
        'song 仅附 song_id，适合直接演奏本机现成版本时使用。ID 必须与曲单一致。\n'
        'score 仅附 score，适用于明确原创短练习或用户确切提供的原谱，不从作品名称推断任何音符。原创不得仿现有作品。'
        '对话中直接提供确切结构化谱由本机校验，不把私谱交给外部模型；更长原谱请用本机 MCP 导入。'
        '建议写明标题、左右手和力度，不填来源摘要。\n'
        'chat 仅附 text，用自然中文回答，单行最多 120 字。曲目或版本不明确时简短澄清，'
        '确实缺少可用谱面时再请用户提供。不要宣称动作已经执行。\n'
        'skip 和 stop 不附其他字段，只在用户明确要求跳过当前曲目或停止并清空队列时分别使用。\n'
        '本机可直接播放的版本（ID 对应标题，仅供参考）\n' + encode(songs).decode() + '\n'
        'JSON Schema\n' + encode(schema).decode())
    return {'ok': True, 'system': system, 'schema': schema,
            'playback_id': '' if playback_id in (None, '') else validate_id(playback_id)}


def reply(session, data):
    check({'command_id', 'expected_playback_id', 'content'} <= data.keys() <= {'command_id', 'expected_playback_id', 'content', 'user_text'},
          '需要 command_id、expected_playback_id、content，可选原始本机用户文本 user_text。')
    operation = validate_id(data['command_id'])
    expected = data['expected_playback_id']
    if expected != '':
        validate_id(expected)
    body = model_object(data['content'])
    check(type(body.get('version')) is int and body['version'] == 1, '仅接受整数版本 1')
    action = body.get('action')
    check(type(action) is str and action in REPLY_FIELD, '不支持该回复动作')
    field = REPLY_FIELD[action]
    check(body.keys() == ({'version', 'action', field} if field else {'version', 'action'}),
          '回复字段缺失或含未知字段')
    if action == 'lookup':
        # Only the local authorized voice turn may subsequently perform the
        # catalog request. This response has no network or playback side effect.
        query = body['query']
        user_text = data.get('user_text')
        check(type(query) is str and 1 <= len(query) <= 64 and query == query.strip()
              and re.fullmatch(r'[A-Za-z0-9\u3400-\u9fff \u00C0-\u024F.-]+', query)
              and type(user_text) is str and 1 <= len(user_text) <= 512
              and query in user_text
              and re.search(r'弹|唱|演奏|播放|点播|乐谱|曲谱|琴谱|简谱|五线谱|谱面|曲目', user_text)
              and any(c.isalpha() for c in query)
              and not re.search(r'歌词|音符|完整原曲|模仿|复刻|重建|下载|密码|密钥|原创|即兴|https?', query, re.I),
              '仅可查询当前用户明确提出的曲名或作者书目信息。')
        return {'ok': True, 'action': 'lookup', 'query': query, 'metadata_only': True}
    if action == 'chat':
        text = body['text']
        check(type(text) is str and len(text) <= 120 and CHAT_TEXT.fullmatch(text),
              '需要 1 至 120 字的单行中文短句')
        ack = session.call('speak_text', command_id=operation, text=text)
        if ack['ok']:
            return {'ok': True, 'action': action, 'text': text, 'spoken': True}
        reason = ack['error']['code']
        if reason in ('busy', 'voice_unavailable', 'speech_failed'):
            return {'ok': True, 'action': action, 'text': text, 'spoken': False, 'reason': reason}
        return dict(ack, action=action)

    # The pet checks its command journal before the playback guard. Checking the
    # snapshot here would incorrectly reject a retry after the first call played.
    guard = {'command_id': operation, 'expected_playback_id': expected}
    if action == 'sing':
        return enqueue_singing(session, checked_dialogue_score(body['score'], data.get('user_text'), singing=True), operation, expected)
    title = None
    if action == 'song':
        song_id = validate_id(body['song_id'])
        catalog = session.call('list_songs')
        if not catalog['ok']:
            return dict(catalog, action=action)
        songs = {s['id']: s['title'] for s in catalog['songs']}
        check(song_id in songs, '这首曲子不在已核对的内置曲库，请提供有权使用的原谱，或明确要求原创短练习。')
        title = songs[song_id]
        ack = session.call('enqueue_song', song_id=song_id, **guard)
    elif action == 'score':
        score = checked_dialogue_score(body['score'], data.get('user_text'))
        title = score.get('title', '临时独奏')
        ack = session.call('enqueue_piano', score=score, **guard)
    else:
        if action == 'stop' and expected:
            cancelled = SINGING.cancel_pending(session, operation, expected)
            if cancelled is not None:
                return cancelled
        check(expected, '跳过和停止需要当前播放 ID')
        ack = session.call({'skip': 'skip_playback', 'stop': 'stop_playback'}[action], **guard)
    if ack['ok'] and title is not None:
        return dict(ack, action=action, title=title)
    return dict(ack, action=action)


def create(data, operation):
    check('prompt' in data and data.keys() <= {'prompt', 'bars', 'bpm'}, '需要创作描述，可选 bars、bpm')
    if 'bpm' in data:
        check(type(data['bpm']) is int, 'bpm 须为整数')
    seed = int.from_bytes(hashlib.sha256(operation.encode() + encode(data)).digest()[:8], 'big')
    return compose(**data, seed=seed)


def interpret(text, songs):
    check(type(text) is str and 0 < len(text.strip()) <= 512 and text.isprintable(), '需要单行文字')
    text = re.sub(r'^(?:(?:请|麻烦|帮我|给我|小鱼|大肥鱼|能不能|你(?!好))[，,。\s]*)+', '', text.strip())
    if text.startswith(('说：', '说:', '朗读', '念一下')):
        return 'speak_text', {'text': text[2 if not text.startswith('念一下') else 3:].lstrip(' ：:')}
    line = re.sub(r'[\s，。！、？,.!《》]', '', text)
    if line in ('停止', '停', '停一下', '停止演奏', '别弹了', '停下来', '暂停'):
        return 'stop_playback', {}
    if line in ('停止说话', '安静', '别说了'):
        return 'stop_speaking', {}
    if line in ('下一首', '跳过', '切歌'):
        return 'skip_playback', {}
    if line in ('你好', '在吗', '早上好', '晚上好', '你好呀', '你好啊'):
        return 'speak_text', {'text': '我在呀，想听什么曲子？'}
    if line.endswith(('吗', '吧', '好吗')):
        line = re.sub(r'(好吗|吗|吧)$', '', line)
    title = re.sub(r'^(?:接下来|接着|再|下一首|来|弹奏|演奏|弹|播放|点播|一下|一首|一曲|一段|给我|钢琴曲)+', '', line)
    entries = {re.sub(r'\s', '', s['title']): s['id'] for s in songs}
    entries.update({'卡农': 'canon', '爱丽丝': 'elise', '月光奏鸣曲': 'clair', '致艾丽丝': 'elise', '卡侬': 'canon'})
    if title in entries and entries[title] in {s['id'] for s in songs}:
        return 'enqueue_song', {'song_id': entries[title]}
    check('《' not in text and '》' not in text, '曲库没有这首曲子，请先提供乐谱。')
    if (re.search('原创|即兴|创作|编一|写一|生成|随便弹|随便来', line) or
            title in ('音乐','钢琴曲','曲子','轻音乐','钢琴','音乐吧') or
            line in ('演奏','演奏一首钢琴曲','演奏钢琴曲','弹钢琴','弹一首','来一首','弹一首钢琴曲') or
            (re.search('演奏|弹|来一', line) and re.search('温柔|安静|轻快|欢快|激昂|忧伤|悲伤|舒缓|三拍|俏皮|圆舞曲|治愈|摇篮曲|快乐|柔和|小调|活泼|华尔兹|热血|可爱|慢一点|快一点', line))):
        args = {'prompt': text}
        length = re.search(r'([0-9]+|[一二两三四五六七八九十]+)小节', line)
        if length:
            n = length.group(1).replace('两', '二')
            digits = '零一二三四五六七八九'
            if n.isdigit():
                args['bars'] = int(n)
            elif re.fullmatch('[一二三]?十[一二三四五六七八九]?', n):
                a, b = n.split('十')
                args['bars'] = (digits.index(a) if a else 1)*10+(digits.index(b) if b else 0)
            else:
                check(len(n) == 1 and n in digits, '请用数字指定小节数')
                args['bars'] = digits.index(n)
        tempo = re.search(r'([0-9]+)(?:bpm|拍每分钟)|每分钟([0-9]+)拍', line.lower())
        if tempo:
            args['bpm'] = int(tempo.group(1) or tempo.group(2))
        return 'generate', args
    raise ValueError('没有匹配到曲目或指令。可说「弹卡农」「即兴弹一段轻快的音乐」，或提供乐谱。')


def route(session, method, path, data):
    if method == 'GET':
        if path == '/v1/dialogue':
            return dialogue(session)
        if path == '/v1/score-schema':
            schema = score_schema(session)
            return {'ok': True, 'score': schema, 'generation': model_contract(schema),
                    'singing': singing_contract(schema),
                    'modes': {'1': 'piano_and_voice', '2': 'piano_and_voice', '3': 'piano_only'}}
        if path in ('/v1/status', '/v1/songs'):
            result = session.call('get_status' if path.endswith('status') else 'list_songs')
            if path == '/v1/status' and result['ok']:
                singing = SINGING.status(session)
                if singing is not None:
                    result['singing'] = singing
            return result
        raise LookupError()
    if method == 'POST' and path == '/v1/reply':
        return reply(session, data)
    if path.startswith('/v1/tools/'):
        name = path[len('/v1/tools/'):]
        check(name in DIRECT, '该工具不在 API 许可列表中')
        return session.call(name, **data)
    if path not in ('/v1/generate', '/v1/perform', '/v1/sing', '/v1/command', '/v1/model-response'):
        raise LookupError()
    data = data.copy()
    operation = validate_id(data.pop('command_id', uuid.uuid4().hex))
    guard = {}
    if path != '/v1/generate' and 'expected_playback_id' in data:
        value = data.pop('expected_playback_id')
        guard['expected_playback_id'] = '' if value == '' else validate_id(value)
    if path == '/v1/command':
        check(data.keys() == {'text'}, '需要 text')
        response = session.call('list_songs')
        if not response['ok']:
            return response
        action, data = interpret(data['text'], response['songs'])
        if action != 'generate':
            check(not guard or action not in ('speak_text', 'stop_speaking'), '说话命令不使用播放 ID')
            return session.call(action, command_id=operation, **data, **guard)
    source = 'local'
    if path == '/v1/sing':
        check(data.keys() == {'score'}, '请提交带词谱 score')
        return enqueue_singing(session, validate_singing(data['score'], provided=True),
                               operation, guard.get('expected_playback_id'))
    if path == '/v1/model-response':
        check(data.keys() <= {'content', 'user_text'} and 'content' in data, '需要模型 JSON 正文 content 和本机原始用户文本 user_text。')
        raw = model_object(data['content'])
        if raw.get('version') in (1, 2):
            return enqueue_singing(session, checked_dialogue_score(raw, data.get('user_text'), singing=True), operation, guard.get('expected_playback_id'))
        score, source = checked_dialogue_score(raw, data.get('user_text')), 'model_response'
    elif path == '/v1/perform' and data.keys() == {'score'}:
        if isinstance(data['score'], dict) and data['score'].get('version') in (1, 2):
            return enqueue_singing(session, validate_singing(data['score'], provided=True),
                                   operation, guard.get('expected_playback_id'))
        score, source = validate_piano(data['score']), 'provided'
    else:
        score = create(data, operation)
    if path == '/v1/generate':
        return {'ok': True, 'command_id': operation, 'source': source, 'score': score}
    ack = session.call('enqueue_piano', score=score, command_id=operation, **guard)
    if ack['ok']:
        ack.update(source=source, score=score)
    return ack


class Request(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass  # No transcripts, scores or request bodies on disk.

    def setup(self):
        self.request.settimeout(5)
        super().setup()

    def send_json(self, code, data):
        raw = encode(data)
        self.send_response(code)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Connection', 'close')
        self.send_header('Content-Length', str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def respond(self):
        try:
            check(not self.headers.get('Origin') and not self.headers.get('Transfer-Encoding'), '不接受网页或分块请求')
            data = {}
            if self.command == 'POST':
                check(self.headers.get_content_type() == 'application/json', '需要 application/json')
                lengths = self.headers.get_all('Content-Length', [])
                check(len(lengths) == 1 and lengths[0].isdigit(), '缺少有效的请求长度')
                size = int(lengths[0])
                check(0 < size <= WIRE_LIMIT, '单次请求上限 512 KiB')
                raw = self.rfile.read(size)
                check(len(raw) == size, '请求不完整')
                data = decode(raw)
            session = Session(SERVER)
            try:
                reply = route(session, self.command, self.path, data)
            finally:
                session.close()
            self.send_json(200 if reply['ok'] else 409, reply)
        except (UnicodeError, RecursionError, json.JSONDecodeError, TypeError):
            self.send_json(400, {'ok': False, 'error': {'code': 'bad_json', 'message': '无效的 JSON 请求'}})
        except ValueError as exc:
            self.send_json(422, {'ok': False, 'error': {'code': 'invalid_arguments', 'message': str(exc)[:180]}})
        except LookupError:
            self.send_json(404, {'ok': False, 'error': {'code': 'unknown_endpoint', 'message': '没有这项接口'}})
        except Exception:
            self.send_json(503, {'ok': False, 'error': {'code': 'unavailable', 'message': '桌宠或服务暂不可用'}})

    do_GET = do_POST = respond


class PrivateAPI(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True
    slots = threading.BoundedSemaphore(6)

    def verify_request(self, request, address):
        uid, gid = ctypes.c_uint(), ctypes.c_uint()
        libc = ctypes.CDLL(None)
        return (libc.getpeereid(request.fileno(), ctypes.byref(uid), ctypes.byref(gid)) == 0
                and uid.value == os.geteuid() and self.slots.acquire(blocking=False))

    def process_request_thread(self, *args):
        try:
            super().process_request_thread(*args)
        finally:
            self.slots.release()

    def handle_error(self, *args):
        pass


def serve(folder):
    os.umask(0o077)
    directory = Path(folder)
    info = directory.lstat()
    check(stat.S_ISDIR(info.st_mode) and info.st_uid == os.geteuid() and not info.st_mode & 0o077,
          '需要桌宠专用私有目录')
    sock = directory / 'api.sock'
    with open(directory / 'api.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if sock.is_socket():
            sock.unlink()
        with PrivateAPI(str(sock), Request) as server:
            sock.chmod(0o600)
            # Inherit only a lifetime pipe. A crash or MCP disable closes the endpoint.
            threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True).start()
            try:
                sys.stdin.buffer.read(1)
            finally:
                server.shutdown()
                sock.unlink(missing_ok=True)


if __name__ == '__main__':
    if len(sys.argv) != 3 or sys.argv[1] != '--serve':
        raise SystemExit('由鲸鱼娘本机版启动。')
    serve(sys.argv[2])
