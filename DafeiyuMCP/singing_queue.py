"""Bridge a single model reply to import_score plus guarded enqueue_performance.

Only opaque IDs, digests and receipts survive the HTTP request. The app owns
the renderer, playback queue and command journal. Never hold audio or lyrics.
"""
from collections import OrderedDict
from hashlib import sha256
import json
import threading
import time


def failure(uid, code, message):
    return dict(ok=False, action='sing', command_id=uid, phase='failed',
                error=dict(code=code, message=message))


def signature(value):
    return sha256(json.dumps(value, sort_keys=True, ensure_ascii=False,
                             separators=(',', ':')).encode()).hexdigest()


class _Job:
    def __init__(self, uid, digest, expected):
        self.uid = uid
        self.digest = digest
        self.expected = expected
        self.import_id = 'sing-' + signature(uid)[:48]
        self.done = threading.Event()
        self.result = dict(ok=True, command_id=uid, import_id=self.import_id,
                           action='sing', phase='accepted', preparing=True,
                           mode='piano_and_voice')


class SingingQueue:
    """One pending preparation, separate from the desktop's FIFO of playable songs."""
    def __init__(self, session_factory, *, wait_seconds=4, timeout=180, poll=0.2):
        self.factory = session_factory
        self.wait = wait_seconds
        self.timeout = timeout
        self.poll = poll
        self.lock = threading.RLock()
        self.jobs = OrderedDict()
        self.owned = OrderedDict()
        self.pending = None

    def _release(self, session, state, key):
        """Only this API's temporary scores, never an active or queued score."""
        if (key not in self.owned or key == state.get('current_song')
                or key == (state.get('performance') or {}).get('score_id')
                or any(item.get('score_id') == key for item in state.get('queue', []))):
            return False
        ack = session.call('discard_score', score_id=key, command_id='free-' + signature(key)[:40])
        if ack['ok'] or (ack.get('error') or {}).get('code') == 'unknown_score':
            self.owned.pop(key, None)
        return ack['ok']

    def _finish(self, job, ack):
        with self.lock:
            if not job.done.is_set():
                # Do not retain MCP snapshots (including unrelated queue items).
                for field in ('ok', 'phase', 'queue_id', 'error', 'replayed'):
                    if field in ack:
                        job.result[field] = ack[field]
                job.result['preparing'] = False
                if self.pending is job:
                    self.pending = None
                job.done.set()
            return job.result.copy()

    def _fail(self, job, reply):
        error = reply.get('error') or {}
        return self._finish(job, failure(job.uid, error.get('code', 'singing_failed'),
                                         error.get('message', '弹唱准备失败，请检查本机歌声引擎。')))

    def status(self, session):
        with self.lock:
            if not self.jobs:
                return None
            result = next(reversed(self.jobs.values())).result.copy()
        if result['ok'] and not result['preparing']:
            query = session.call('get_status', query_id=result['command_id'])
            if query['ok']:
                op = query['operation']
                result.update(phase=op['phase'], error=op.get('error'), ok=not op.get('error'))
        return result

    def pending_id(self):
        with self.lock:
            return self.pending.import_id if self.pending else None

    def cancel_pending(self, session, uid, expected):
        # A stale model reply must never stop a different preparation.
        with self.lock:
            job = self.pending
            if not job or expected != job.import_id:
                return None
            self._finish(job, dict(ok=False, phase='stopped',
                                   error=dict(code='cancelled', message='已取消准备弹唱。')))
            state = session.call('get_status')
            if state['ok']:
                self._release(session, state['state'], job.result.get('score_id'))
            return dict(ok=True, command_id=uid, phase='completed', action='stop')

    def submit(self, session, score, command_id, expected_playback_id):
        started = time.monotonic()
        digest = signature((score, expected_playback_id))
        with self.lock:
            known = self.jobs.get(command_id)
            if known:
                if known.digest != digest:
                    return failure(command_id, 'command_conflict', '这个命令 ID 已用于另一项操作。')
                return dict(known.result, replayed=True)
            if self.pending:
                return failure(command_id, 'busy', '已有唱谱正在准备。')
            job = _Job(command_id, digest, expected_playback_id)
            if len(self.jobs) >= 128:
                self.jobs.popitem(last=False)
            self.jobs[command_id] = self.pending = job
        try:
            snapshot = session.call('get_status')
            if not snapshot['ok']:
                return self._fail(job, snapshot)
            active = snapshot['state'].get('playback_id') or ''
            if job.expected is None:
                job.expected = active
            elif job.expected != active:
                return self._finish(job, failure(job.uid, 'playback_changed', '当前播放已变化，本次未点唱。'))
            with self.lock:
                if job.done.is_set():
                    return job.result.copy()
                ack = session.call('import_score', score=score, command_id=job.import_id)
                # The desktop has three temporary slots. On an explicit
                # rejection only, reclaim the oldest idle API-owned slot.
                if not ack['ok'] and (ack.get('error') or {}).get('code') == 'score_limit':
                    state = ack.get('state') or {}
                    for key in list(self.owned):
                        if 'queue' in state and self._release(session, state, key):
                            job.import_id += '-2'
                            job.result['import_id'] = job.import_id
                            ack = session.call('import_score', score=score, command_id=job.import_id)
                            break
                if not ack['ok']:
                    return self._fail(job, ack)
                job.result['score_id'] = ack['score_id']
                if not ack.get('cached') and not ack.get('replayed'):
                    self.owned[ack['score_id']] = job.import_id
                    if len(self.owned) > 3:
                        self.owned.popitem(last=False)
                elif ack['score_id'] in self.owned:
                    self.owned.move_to_end(ack['score_id'])
            # A cached score is ready immediately. For a cold engine, keep
            # polling beyond the local client's 8s HTTP deadline if necessary.
            if ack.get('available'):
                return self._enqueue(session, job)
            worker = threading.Thread(target=self._prepare, args=(job, started + self.timeout),
                                      daemon=True, name='singing-ready')
            worker.start()
            job.done.wait(max(0, started + self.wait - time.monotonic()))
            with self.lock:
                return job.result.copy()
        except Exception:
            return self._finish(job, failure(job.uid, 'singing_unconfirmed', '未确认弹唱请求，请先查看状态。'))

    def _enqueue(self, session, job):
        with self.lock:
            if job.done.is_set():
                return job.result.copy()
            ack = session.call('enqueue_performance', command_id=job.uid,
                               score_id=job.result['score_id'], mode='piano_and_voice',
                               expected_playback_id=job.expected)
            return self._finish(job, ack)

    def _prepare(self, job, deadline):
        # The request handler closes its own stdio connection when it returns.
        # This worker always owns an independent MCP connection.
        session = None
        try:
            session = self.factory()
            while not job.done.is_set() and time.monotonic() < deadline:
                status = session.call('get_status', query_id=job.import_id)
                if not status['ok']:
                    return self._fail(job, status)
                op, state = status['operation'], status['state']
                if op['phase'] not in ('accepted', 'in_progress', 'completed') or op.get('error'):
                    return self._fail(job, op)
                if op.get('score_id') != job.result['score_id'] or op.get('mode', 'piano_and_voice') != 'piano_and_voice':
                    return self._finish(job, failure(job.uid, 'score_changed', '唱谱状态已变化。'))
                change = state.get('last_change') or {}
                if ((state.get('playback_id') or '') != job.expected
                        or (change.get('name') in ('stop_playback', 'clear_queue')
                            and change.get('phase') == 'completed')):
                    return self._finish(job, failure(job.uid, 'playback_changed', '播放已改变，取消本次点唱。'))
                if time.monotonic() >= deadline:
                    break
                with self.lock:
                    for key in ('prepared_ms', 'total_ms'):
                        if key in op:
                            job.result[key] = op[key]
                if op.get('available') is True:
                    return self._enqueue(session, job)
                if op['phase'] == 'completed':
                    return self._finish(job, failure(job.uid, 'score_unavailable', '临时唱谱已失效。'))
                job.done.wait(self.poll)
            return self._finish(job, failure(job.uid, 'singing_timeout', '等待首句超时，未自动播放。'))
        except Exception:
            return self._finish(job, failure(job.uid, 'singing_unconfirmed', '未确认弹唱状态，请检查本机连接。'))
        finally:
            if session is not None:
                session.close()
