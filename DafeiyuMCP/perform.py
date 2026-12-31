"""Import one user-supplied private score via MCP stdio and perform it."""
import argparse
from pathlib import Path
import hashlib
import json
import sys
import time
import uuid
from client import Session


def require(reply):
    if not reply["ok"]:
        raise RuntimeError(reply["error"]["message"])
    return reply


def ready_to_play(op,elapsed=None):
    """Leave headroom for slow, non-repeating verses when starting a long score."""
    if not op.get("available"):
        return False
    if op["phase"]=="completed":
        return True
    if op.get("engine")=="yu01-live-v1":
        return op["phase"]=="in_progress"
    # A cold render at less than 1.25x can fall behind in a new verse.
    # An attached client does not know how long an existing job has run.
    fast=elapsed is not None and op["prepared_ms"]>=1250*elapsed
    reserve=min(40000,op["total_ms"]//5) if fast else min(72000,op["total_ms"]//3)
    return op["phase"]=="in_progress" and op["prepared_ms"]>=reserve


def perform(session, path, *, enqueue_only=False):
    with path.open("rb") as stream:
        raw=stream.read(1024*1024+1)
    if len(raw)>1024*1024:
        raise ValueError("JSON 文件超过 1 MiB，请先检查内容或去除空白。")
    score=json.loads(raw)
    if not isinstance(score,dict):
        raise ValueError("需要结构化 JSON 乐谱。")
    piano=score.get("version")==3
    mode="piano_only" if piano else "piano_and_voice"
    action="钢琴独奏" if piano else "弹唱"
    before=require(session.call("get_status"))["state"]
    supports_queue=bool(before.get("queue_limit") and before.get("status_token"))
    if enqueue_only and not supports_queue:
        raise RuntimeError("接播需要鲸鱼娘 5.9 和 MCP 1.5.0 或更新版本。")
    if piano and mode not in before.get("performance_modes",[]):
        raise RuntimeError("双手独奏需要鲸鱼娘 5.8 或更新版本。")
    current=before["playback_id"]
    # Keep only a receipt tied to this exact input beside the private score.
    receipt=path.with_suffix(".receipt.json")
    digest=hashlib.sha256(raw).hexdigest()
    job=None
    started=None
    if receipt.exists():
        data=json.loads(receipt.read_bytes())
        if data["sha256"]==digest:
            status=session.call("get_status",query_id=data["id"])
            if status["ok"]:
                op=status["operation"]
                if op["name"]=="import_score" and (op["phase"] in ("accepted","in_progress") or op["available"]):
                    job=data["id"]
    if not job:
        job="import-"+uuid.uuid4().hex
        print("通过 MCP 导入双手钢琴谱。" if piano else "通过 MCP 导入乐谱，本机合成中…",flush=True)
        started=time.monotonic()
        require(session.call("import_score",command_id=job,score=score))
        receipt.write_text(json.dumps({"sha256":digest,"id":job}))
    limit=time.monotonic()+1810
    reported=-1
    while time.monotonic()<limit:
        progress=require(session.call("get_status",query_id=job))
        op=progress["operation"]
        if ready_to_play(op,time.monotonic()-started if started is not None else None):
            break
        if op["phase"] not in ("accepted","in_progress"):
            raise RuntimeError((op.get("error") or {}).get("message","临时乐谱已失效。"))
        prepared=op.get("prepared_ms",0)//1000
        if prepared>reported and "total_ms" in op:
            print(f"大肥鱼已准备 {prepared} / {op['total_ms']//1000} 秒。",flush=True)
            reported=prepared
        if supports_queue:
            require(session.call("wait_for_status",after=progress["state"]["status_token"]))
        else:
            time.sleep(.4)
    else:
        raise RuntimeError("合成等待超时。")
    playback="play-"+uuid.uuid4().hex
    first_sample=None
    if supports_queue:
        ack=require(session.call("enqueue_performance",score_id=op["score_id"],mode=mode,command_id=playback))
        if ack.get("queue_id")!=playback or ack["phase"] not in ("queued","accepted"):
            raise RuntimeError("没有收到预期的队列回执。")
        print(f"{action}已{'排队' if ack['phase']=='queued' else '接收'}，命令 ID 为 {playback}",flush=True)
        if enqueue_only:
            return playback
        while ack.get("operation",ack).get("phase")=="queued":
            require(session.call("wait_for_status",after=ack["state"]["status_token"]))
            ack=require(session.call("get_status",query_id=playback))
        if "operation" in ack:
            first_sample=ack
    else:
        limit=time.monotonic() + max(10,(before["duration_ms"]-before["elapsed_ms"])/1000+10)
        while True:
            state=require(session.call("get_status"))["state"]
            if state["playback"] in ("idle","listening","ready"):
                break
            if state["playback_id"] not in (None,current) or time.monotonic()>limit:
                raise RuntimeError("桌宠正在忙，本次未打断播放。")
            time.sleep(.4)
        require(session.call("play_performance",score_id=op["score_id"],mode=mode,command_id=playback))
        print(f"已通过 MCP 发送{action}请求。",flush=True)
    heard=False
    until=time.monotonic()+op.get("total_ms",360000)/1000+10+(1810 if op["phase"]!="completed" else 0)
    while time.monotonic()<until:
        response=first_sample or require(session.call("get_status",query_id=playback))
        first_sample=None
        phase=response["operation"]["phase"]
        state=response["state"]
        if phase=="completed":
            if not heard:
                raise RuntimeError("未观察到琴声。" if piano else "未观察到双轨同时输出。")
            print(f"{action}结束。")
            return
        if phase not in ("accepted","in_progress") or state["playback_id"]!=playback:
            raise RuntimeError(f"此次{action}已中止。")
        perf=state["performance"]
        if piano and (perf["mode"]!=mode or perf["voice_active"]):
            raise RuntimeError("独奏模式或人声轨异常。")
        if not heard and perf["piano_active"] and (piano or perf["voice_active"]):
            heard=True
            print("钢琴正在独奏。" if piano else "钢琴与歌声正在同时输出。",flush=True)
        if supports_queue and heard:
            require(session.call("wait_for_status",after=state["status_token"]))
        else:
            time.sleep(.05)
    raise RuntimeError("等待播放结束超时。")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description="把本机核对过的结构化乐谱交给大肥鱼")
    parser.add_argument("path",type=Path,help="私有乐谱 JSON")
    parser.add_argument("--enqueue",action="store_true",help="入队后立即返回命令 ID，空闲时直接播放")
    args=parser.parse_args()
    session=Session(Path(__file__).resolve().parent/"构建/dafeiyu-mcp")
    try:
        perform(session,args.path,enqueue_only=args.enqueue)
    except (ValueError,RuntimeError,KeyError,OSError) as exc:
        sys.exit(str(exc))
    finally:
        session.close()
