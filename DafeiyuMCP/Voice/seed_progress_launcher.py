"""Observability-only local launcher for pinned Seed-VC inference.
Do not modify the installed source or change its acoustic parameters.
"""
import ast,hashlib,json,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/"work/SeedVCTrial/seed-vc/inference.py"
MANIFEST=ROOT/"Installer/model-manifest.json"

def pinned(source=SOURCE,manifest=MANIFEST):
    raw=source.read_bytes();expected=json.loads(manifest.read_text())["seed_inference_sha256"]
    # This observation recipe is specifically reviewed against one pinned code
    # version. A new installer revision needs an updated recipe, not guesses.
    known="6dfa4da9ec0183fbaf2e44497839746602cef0133a1e37fce80fb6404c8a893f"
    if expected!=known or hashlib.sha256(raw).hexdigest()!=known:raise ValueError("pinned Seed observation source mismatch")
    before=raw.decode("utf8");text=before
    def insert(anchor,added):
        nonlocal text
        if text.count(anchor)!=1:raise ValueError("observation source mismatch")
        text=text.replace(anchor,added+anchor,1)
    insert("    model, semantic_fn, f0_fn, vocoder_fn, campplus_model, mel_fn, mel_fn_args = load_models(args)\n","    _dfy_child('model_load')\n")
    insert("    # Process audio\n","    _dfy_child('features')\n")
    insert("    # if source audio less than 30 seconds, whisper can handle in one forward\n",
           "    _dfy_sem_count = 1 + max(0, (converted_waves_16k.size(-1)-16000*30+16000*25-1)//(16000*25))\n    _dfy_sem_done = 0\n    _dfy_child('features', feature='semantic', feature_index=0, feature_count=_dfy_sem_count)\n")
    insert("            buffer = chunk[:, -16000 * overlapping_time:]\n",
           "            _dfy_sem_done += 1\n            _dfy_child('features', feature='semantic', feature_index=_dfy_sem_done, feature_count=_dfy_sem_count)\n")
    insert("    ori_waves_16k = torchaudio.functional.resample(ref_audio, sr, 16000)\n",
           "    _dfy_child('features', feature='semantic', feature_index=_dfy_sem_count, feature_count=_dfy_sem_count)\n    _dfy_child('features', feature='reference')\n")
    insert("    mel = mel_fn(source_audio.to(device).float())\n","    _dfy_child('features', feature='mel')\n")
    insert("        F0_ori = f0_fn(ori_waves_16k[0], thred=0.03)\n","        _dfy_child('features', feature='pitch')\n")
    insert("    # Length regulation\n","    _dfy_child('features', feature='regulation')\n")
    insert("    # generate chunk by chunk and stream the output\n",
           "    _dfy_stable = 0\n    _dfy_block = 0\n    _dfy_stride = max_source_window - overlap_frame_len\n    _dfy_blocks = 1 + max(0, (cond.size(1) - max_source_window + _dfy_stride - 1) // _dfy_stride)\n")
    insert("        chunk_cond = cond[:, processed_frames:processed_frames + max_source_window]\n",
           "        _dfy_block += 1\n        _dfy_started = time.monotonic()\n        _dfy_child('convert', block=_dfy_block, blocks=_dfy_blocks, converted=_dfy_stable)\n")
    out=[];count=0
    for line in text.splitlines(keepends=True):
        out.append(line)
        if line.strip()=="generated_wave_chunks.append(output_wave)":
            i=line[:len(line)-len(line.lstrip())]
            out.append(i+"_dfy_stable += int(len(output_wave))\n")
            out.append(i+"_dfy_child('convert', block=_dfy_block, blocks=_dfy_blocks, converted=_dfy_stable, last_block_ms=max(1, round((time.monotonic()-_dfy_started)*1000)))\n")
            count+=1
    if count!=4:raise ValueError("unrecognized prefix branches")
    text="".join(out)
    insert("    vc_wave = torch.tensor(np.concatenate(generated_wave_chunks))[None, :].float()\n","    _dfy_child('finalize', converted=_dfy_stable, block=_dfy_block, blocks=_dfy_blocks)\n")
    insert("import os\n",'''# Observation only; no model/audio changes.
def _dfy_child(phase, **values):
    import sys,json
    # Telemetry must never be a requirement for successful synthesis.
    try:
        sys.stderr.write("DFY_CHILD_V1 "+json.dumps({"phase":phase,**values},separators=(",",":"))+"\\n")
        sys.stderr.flush()
    except (OSError,ValueError):
        pass

''')
    ast.parse(text)
    return before,text

def main():
    _,text=pinned()
    if sys.argv[1:]==["--verify-only"]:
        print("pinned observation recipe verified");return
    sys.path.insert(0,str(SOURCE.parent))
    sys.argv[0]=str(SOURCE)
    # Run precisely the pinned, instrumented original script with the same
    # argv, cwd, model state, random draws and output path; no wrapper RNG.
    exec(compile(text,str(SOURCE),"exec"),{"__name__":"__main__","__file__":str(SOURCE),"__package__":None})
if __name__=="__main__":main()
