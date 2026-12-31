"""Opt-in single-pet, short audible integration. No microphone or cloud requests."""
import http.client
import json
import socket
import subprocess
import time
import uuid
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from client import Session
from composer import validate_piano

sock = subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip()+'local.tide.dafeiyu.v1/api.sock'
tag = 'desk-'+uuid.uuid4().hex[:15]


def api_call(path, body=None, code=200):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(8)
        s.connect(sock)
        raw = b'' if body is None else json.dumps(body, ensure_ascii=False).encode()
        method = 'GET' if body is None else 'POST'
        s.sendall((f'{method} /v1/{path} HTTP/1.0\r\nHost: localhost\r\nContent-Type: application/json\r\n'
                   f'Content-Length: {len(raw)}\r\n\r\n').encode() + raw)
        response = http.client.HTTPResponse(s)
        response.begin()
        result = json.loads(response.read())
        assert response.status == code, (response.status, result.get('error'))
        return result


def run(mcp):
    def state():
        ack=mcp.call('get_status')
        assert ack['ok'],ack['error']
        return ack['state']
    s=state()
    assert s['playback']=='idle' and not s['queue'] and s['local_api'], '请先让桌宠进入待机'
    assert api_call('status')['state']['app_version']=='6.0'
    schema=api_call('score-schema')
    assert schema['generation']['properties']['version']['enum']==[3]
    assert len(api_call('songs')['songs'])==22
    print('PASS real HTTP over private Unix socket, 22 songs, score schema v1/v2/v3')
    req=dict(command_id=tag+'-a',prompt='两小节俏皮的圆舞曲',bars=2,bpm=158)
    score=validate_piano(api_call('generate',req)['score'])
    assert state()['playback']=='idle'
    invalid=dict(score,notes=[dict(score['notes'][0],midi=109)])
    assert not api_call('perform',dict(score=invalid),422)['ok']
    assert not api_call('model-response',dict(content='{"name":"stop_playback"}'),422)['ok']
    print('PASS original v3 generation without playback, invalid pitch and tool-like response rejected')
    sid=tag+'-speech'
    start=time.monotonic()
    ack=api_call('command',dict(text='大肥鱼，你好呀',command_id=sid))
    assert ack['phase']=='accepted' and ack['state']['playback']=='synthesizing'
    signals=[]
    while time.monotonic()-start < 35:
        ack=mcp.call('get_status',query_id=sid)
        s=ack['state']
        if s['playback']=='speaking' and s['output_active'] and s['speech']['mouth_open']>0.08:
            signals.append((time.monotonic()-start,s['speech']['mouth_open'],s['elapsed_ms'],s['duration_ms']))
        if ack['operation']['phase'] not in ('accepted','in_progress'):
            break
        time.sleep(0.045)
    assert ack['operation']['phase']=='completed' and s['playback']=='idle' and len(signals)>3,(ack['operation'],len(signals))
    print('PASS',s['speech_voice'],'completed, first voice %.2fs, max mouth %.3f, %d active samples, duration %dms' %
          (signals[0][0],max(x[1] for x in signals),len(signals),signals[0][-1]))
    other=tag+'-cancel'
    assert mcp.call('speak_text',text='小鱼收到了。',command_id=other)['ok']
    assert mcp.call('stop_speaking')['ok']
    assert mcp.call('get_status',query_id=other)['operation']['phase']=='stopped'
    print('PASS cancel synthesis via MCP, no late speech')
    assert state()['playback']=='idle'
    req['expected_playback_id']=''
    a=api_call('perform',req)
    assert a['phase']=='accepted' and a['score']==score
    assert api_call('perform',req)['replayed']
    assert not mcp.call('speak_text',text='不会打断正在演奏的音乐。')['ok']
    # Return an offline generated score in model-body form. No model call.
    bID=tag+'-b'
    second=api_call('generate',dict(prompt='轻快短曲',bars=2,bpm=148))['score']
    del second['source_sha256']
    b=api_call('model-response',dict(content=json.dumps(second),user_text='即兴弹一段轻快短曲',command_id=bID,expected_playback_id=req['command_id']))
    assert b['phase']=='queued' and len(b['state']['queue'])==1
    active=set()
    hands=set()
    for _ in range(260):
        s=state()
        if s['playback']=='idle':
            break
        perf=s.get('performance',{})
        if s['active_keys'] and perf.get('piano_active'):
            active.add(s['playback_id'])
            for hand in ('left','right'):
                if perf.get(hand+'_pressed'):
                    hands.add(hand)
        time.sleep(0.055)
    assert s['playback']=='idle' and not s['queue'] and hands=={'left','right'},(s['playback'],hands)
    assert active=={req['command_id'],bID},active
    for i in active:
        assert mcp.call('get_status',query_id=i)['operation']['phase']=='completed'
    print('PASS generate → perform → deduplicate → queue simulated provider result, active keys, piano output, both hands, 2 natural finishes, idle')


if __name__=='__main__':
    assert sys.argv[1:]==['--play'], 'pass --play for a short audible test'
    session=Session(ROOT/'构建'/'dafeiyu-mcp')
    try:
        run(session)
    finally:
        session.close()
