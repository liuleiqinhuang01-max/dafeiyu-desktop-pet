"""Drive the replay client with a recording fake. No app, audio, or private data."""
import contextlib
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from perform import perform


class Session:
    def __init__(self,cached,piano=False):
        self.cached=cached
        self.piano=piano
        self.mode="piano_only" if piano else "piano_and_voice"
        self.actions=[]
        self.events=iter([0,29000,40500])
        self.first=True

    def call(self,name,**args):
        state=dict(playback_id=None,duration_ms=0,elapsed_ms=0,playback='idle',performance_modes=[self.mode])
        reply=dict(ok=True,state=state)
        if name=='get_status':
            job=args.get('query_id')
            if not job:
                return reply
            if job.startswith('play-'):
                if self.first:
                    self.first=False
                    state.update(playback_id=job,performance=dict(piano_active=True,voice_active=not self.piano,mode=self.mode))
                    return dict(reply,operation={'phase':'in_progress'})
                return dict(reply,operation={'phase':'completed'})
            if self.cached or self.piano:
                assert job=='same' if self.cached else job.startswith("import-")
                op=dict(name='import_score',phase='completed',available=True,score_id='ok')
            else:
                n=next(self.events)
                op=dict(phase='in_progress',available=n>0,score_id='ok',total_ms=231000,prepared_ms=n)
            return dict(reply,operation=op)
        self.actions.append(name)
        if name=='import_score':
            assert not self.cached and set(args)=={'command_id','score'}
        else:
            assert name=='play_performance' and args['score_id']=='ok' and args['mode']==self.mode
        return dict(reply,phase='accepted')


with tempfile.TemporaryDirectory() as folder, patch('perform.time.sleep',lambda _:None):
    path=Path(folder)/'input.json'
    path.write_text('{}')
    for cached in (False,True):
        if cached:
            digest=hashlib.sha256(path.read_bytes()).hexdigest()
            path.with_suffix('.receipt.json').write_text(json.dumps({'id':'same','sha256':digest}))
        session=Session(cached)
        with contextlib.redirect_stdout(io.StringIO()):
            perform(session,path)
        assert session.actions==([] if cached else ['import_score'])+['play_performance']
    print('PASS cold waits for reserve, warm receipt skips import, one playback command with score ID only')
    path.write_text('{"version":3}')
    session=Session(False,piano=True)
    with contextlib.redirect_stdout(io.StringIO()):
        perform(session,path)
    assert session.actions==['import_score','play_performance']
    print('PASS changed score ignores stale receipt, v3 selects piano_only and accepts silent voice track')


class QueueSession(Session):
    def __init__(self):
        super().__init__(False,piano=True)
        self.wakes=0

    def call(self,name,**args):
        if name=="enqueue_performance":
            assert args["score_id"]=="ok" and args["mode"]=="piano_only"
            self.actions.append(name)
            return dict(ok=True,queue_id=args["command_id"],phase="queued",state={"status_token":"queued"})
        if name=="wait_for_status":
            assert args["after"]==("queued" if self.wakes==0 else "playing")
            self.wakes+=1
            return dict(ok=True,changed=True)
        reply=super().call(name,**args)
        reply["state"].update(status_token="playing",queue_limit=16)
        return reply


with tempfile.TemporaryDirectory() as folder, patch('perform.time.sleep',lambda _:None):
    for detach in [True,False]:
        path=Path(folder)/f'queue-{detach}.json'
        path.write_text('{"version":3}')
        s=QueueSession()
        with contextlib.redirect_stdout(io.StringIO()):
            response=perform(s,path,enqueue_only=detach)
        assert s.actions==['import_score','enqueue_performance']
        if detach:
            assert response.startswith('play-') and not s.wakes
        else:
            assert response is None and s.wakes==2
    print('PASS v5.9 enqueues once, detached receipt or event-driven foreground completion')
