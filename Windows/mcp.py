"""Minimal stdio MCP bridge, no listening TCP ports."""
import argparse,json,sys
from multiprocessing.connection import Client
from protocol import address,read_key,MAX_LINE,TOOLS,schema_for,validate_call
from release_version import PRODUCT_VERSION,require_version

def request(name,args):
    validate_call(name,args)
    with Client(address(),family="AF_PIPE",authkey=read_key()) as c:
        c.send_bytes(json.dumps({"name":name,"arguments":args},ensure_ascii=False,allow_nan=False).encode())
        if not c.poll(4):raise TimeoutError("pet timeout")
        return json.loads(c.recv_bytes(MAX_LINE))
def handle(msg,call=request):
    if not isinstance(msg,dict):raise ValueError("invalid request")
    method=msg.get("method");p=msg.get("params",{})
    if not isinstance(p,dict):raise ValueError("invalid params")
    if method=="initialize":return {"protocolVersion":"2024-11-05","capabilities":{"tools":{}},"serverInfo":{"name":"dafeiyu-windows","version":require_version()}}
    if method=="ping":return {}
    if method=="tools/list":return {"tools":[{"name":k,"description":k,"inputSchema":schema_for(k)} for k in TOOLS]}
    if method=="tools/call":
        name=p.get("name");args=p.get("arguments",{})
        validate_call(name,args)
        try:r=call(name,args)
        except Exception as e:r={"ok":False,"error":str(e)[:160]}
        return {"content":[{"type":"text","text":json.dumps(r,ensure_ascii=False)}],"isError":not r.get("ok")}
    raise ValueError("unsupported method")
def bounded_messages(stream):
    while True:
        raw=stream.readline(MAX_LINE+1)
        if not raw:return
        if len(raw)>MAX_LINE:
            # Never interpret a suffix of an oversized request as a new command.
            while raw and not raw.endswith(b"\n"):raw=stream.readline(MAX_LINE+1)
            continue
        yield raw
def main():
    parser=argparse.ArgumentParser(description="Dafeiyu local stdio MCP (Windows 6.7 preview)")
    parser.add_argument("--version",action="store_true")
    args=parser.parse_args()
    if args.version:print(require_version());return
    require_version()
    for raw in bounded_messages(sys.stdin.buffer):
        try:
            msg=json.loads(raw)
            if not isinstance(msg,dict) or "id" not in msg:continue
            try:response={"jsonrpc":"2.0","id":msg["id"],"result":handle(msg)}
            except Exception as e:response={"jsonrpc":"2.0","id":msg["id"],"error":{"code":-32602,"message":str(e)[:160]}}
            print(json.dumps(response,ensure_ascii=True),flush=True)
        except (ValueError,TypeError,RecursionError):continue
if __name__=="__main__":main()
