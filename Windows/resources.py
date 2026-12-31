"""Public package resources only; no model/voice/user-data reads or writes."""
import json,struct,sys
from pathlib import Path
from core import normalized
from release_version import PRODUCT_VERSION,VERSION_ERROR
from install_fishy import MANIFEST_ERROR
HERE=Path(__file__).resolve().parent
ROOT=Path(getattr(sys,"_MEIPASS",HERE))
SCORES=ROOT/"Scores" if getattr(sys,"frozen",False) or (ROOT/"Scores").exists() else HERE.parent/"Assets"/"Scores"
PORTRAIT=ROOT/"Whale.png" if getattr(sys,"frozen",False) or (ROOT/"Whale.png").is_file() else HERE.parent/"Assets"/"Whale.png"
PUBLIC_SCORE_IDS=("bach847","bach848","bach849","blackkeys","brahms10","canon","chopin284","clair","elise","entertainer","foreign","handel585","impromptu2","impromptu3","maple","moment3","mozart2","pineapple","reverie","revolution","waterfall","woo55","bach850","bach854","bach855","pathetique2","arabesque1","kinderszenen5","ases","searchlight")
def read_public_scores(folder=SCORES):
    songs={};issues=[]
    for key in PUBLIC_SCORE_IDS:
        path=folder/(key+".json")
        try:
            if path.is_symlink() or path.stat().st_size>384*1024:raise ValueError("invalid score file")
            score=json.loads(path.read_text(encoding="utf8"));normalized(score,False)
            if score.get("id")!=key:raise ValueError("score id mismatch")
            songs[key]=score
        except (OSError,ValueError,TypeError,KeyError,AttributeError):
            issues.append(key)
    return songs,issues
def check_public_resources(folder=SCORES,portrait=PORTRAIT,root=ROOT):
    songs,issues=read_public_scores(folder)
    missing=[]
    if VERSION_ERROR:missing.append(VERSION_ERROR)
    if MANIFEST_ERROR:missing.append(MANIFEST_ERROR)
    for path in (root/"fishy_worker.py",root/"fishy-manifest.json",folder/"SOURCES.md",folder/"SOURCES-ADDITIONS.md"):
        if not path.is_file():missing.append(path.name)
    try:
        with portrait.open("rb") as f:header=f.read(24)
        if len(header)!=24 or header[:8]!=b"\x89PNG\r\n\x1a\n" or header[12:16]!=b"IHDR" or not all(0<x<=8192 for x in struct.unpack(">II",header[16:24])):
            raise ValueError("invalid PNG")
        portrait_ok=True
    except (OSError,ValueError,struct.error):
        portrait_ok=False;missing.append("Whale.png")
    return {"product_version":PRODUCT_VERSION,"public_score_count":len(songs),"public_score_expected":len(PUBLIC_SCORE_IDS),
            "missing_or_invalid_scores":issues,"missing_or_invalid_resources":missing,"portrait_asset":portrait_ok,
            "required_resources_ready":not issues and not missing}
