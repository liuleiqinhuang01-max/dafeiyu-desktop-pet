"""Local named-pipe addressing and shared request validation."""
import os,hashlib,secrets,re,json
from pathlib import Path
MAX_LINE=512*1024
TOOLS={
"get_status":{},"list_songs":{},"list_saved_scores":{},
"play_song":{"song_id":{"type":"string","minLength":1,"maxLength":64}},
"play_saved_score":{"library_id":{"type":"string","pattern":"^[a-f0-9]{64}$"}},
"delete_saved_score":{"library_id":{"type":"string","pattern":"^[a-f0-9]{64}$"}},
"import_score":{"score":{"type":"object"}},
"start_random_show":{"mode":{"type":"string","enum":["mixed","piano"]}},
"skip_playback":{},"stop_playback":{},"speak_text":{"text":{"type":"string","minLength":1,"maxLength":120}},
"stop_speaking":{},"set_speech_voice":{"voice":{"type":"string","enum":["yuyujiang","yuyujie"]}}}
OPTIONAL={"start_random_show":{"mode"}}
def schema_for(name):
    props=TOOLS[name]
    return {"type":"object","properties":props,"required":[k for k in props if k not in OPTIONAL.get(name,set())],"additionalProperties":False}
def validate_call(name,args):
    if not isinstance(name,str) or name not in TOOLS or not isinstance(args,dict):
        raise ValueError("unknown tool or parameters")
    schema=schema_for(name);props=schema["properties"]
    if set(args)-set(props) or set(schema["required"])-set(args):
        raise ValueError("unknown or missing parameters")
    for key,value in args.items():
        prop=props[key]
        if prop["type"]=="object":
            if not isinstance(value,dict):raise ValueError("invalid object")
        elif prop["type"]=="string":
            if not isinstance(value,str):raise ValueError("invalid string")
            if not prop.get("minLength",0)<=len(value)<=prop.get("maxLength",MAX_LINE):raise ValueError("invalid length")
            if "enum" in prop and value not in prop["enum"]:
                raise ValueError("voice_unavailable" if name=="start_random_show" and value=="vocal" else "invalid value")
            if "pattern" in prop and not re.fullmatch(prop["pattern"],value):raise ValueError("invalid identifier")
        else:raise ValueError("unknown schema")
    try:raw=json.dumps({"name":name,"arguments":args},ensure_ascii=False,allow_nan=False).encode()
    except (ValueError,TypeError,RecursionError) as e:raise ValueError("invalid JSON") from e
    if len(raw)>MAX_LINE:raise ValueError("request too large")
    return args
def queued_request_is_current(deadline,epoch,current_epoch,enabled,now):
    return enabled and epoch==current_epoch and now<=deadline
def data_dir(create=True):
    value=os.environ.get("LOCALAPPDATA")
    if os.name=="nt" and not value:raise ValueError("LOCALAPPDATA unavailable")
    p=Path(value or str(Path.home()/".local/share"))/"DafeiyuWindows"
    if create:p.mkdir(parents=True,exist_ok=True)
    return p
def address():
    key=hashlib.sha256(os.path.normcase(str(data_dir(False).absolute())).encode()).hexdigest()[:24]
    return r"\\.\pipe\Dafeiyu-"+key
def read_key(create=False):
    path=data_dir(create)/"mcp-token"
    if path.is_symlink():raise ValueError("invalid local token path")
    if create and not path.exists():
        try:
            with os.fdopen(os.open(path,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600),"wb") as f:f.write(secrets.token_bytes(32))
        except FileExistsError:pass
    if not path.is_file() or path.stat().st_size!=32:raise ValueError("invalid or unavailable local token")
    key=path.read_bytes()
    if len(key)!=32:raise ValueError("invalid local token")
    return key
