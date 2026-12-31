"""Source-only tests for independent experimental singing; no neural models."""
import io,json,sys,tempfile,unittest,struct,hashlib
from pathlib import Path
import numpy as np
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/"DafeiyuMCP/Voice"))
import portable_guide as guide
import seed_singer as bridge
class Tests(unittest.TestCase):
    def plan(self,voice="yuyujiang"):
        return {"voice":voice,"rate":44100,"end":44100,
                "syllables":[{"lyric":"青","notes":[{"on":4410,"off":15435,"midi":64}]},
                             {"lyric":"云","notes":[{"on":17640,"off":32000,"midi":68}]}],"counter":[]}
    def test_supported_and_unsupported(self):
        p=self.plan();self.assertIs(guide.validate(p),p)
        for k,v in [("voice","other"),("end",44100*121),("counter",[{}])]:
            x={**p,k:v}
            with self.assertRaises(ValueError):guide.validate(x)
        for edit in [dict(on=4410,off=4520,midi=64),dict(on=4410,off=15435,midi=80),
                     dict(on=10000,off=15435,midi=60)]:
            x=self.plan();x["syllables"][1]["notes"]=[edit]
            with self.assertRaises(ValueError):guide.validate(x)
    def test_exact_prefix_and_rest(self):
        class FakeSpeech:
            def __init__(self,voice):self.voice=voice
            def close(self):pass
        old,choose=guide.Speech,guide.choose_word
        guide.Speech=FakeSpeech
        guide.choose_word=lambda source,w:(np.full(w["notes"][-1]["off"]-w["notes"][0]["on"],.125,dtype="<f4"),{})
        try:
            p=self.plan();sink=io.BytesIO();guide.perform(p,sink)
            got=np.frombuffer(sink.getvalue(),dtype="<f4")
            expect=np.zeros(p["end"],dtype="<f4");expect[4410:15435]=.125;expect[17640:32000]=.125
            self.assertTrue(np.array_equal(got,expect))
        finally:guide.Speech=old;guide.choose_word=choose
    def test_cache_key_isolated_from_legacy(self):
        p=self.plan()
        old=hashlib.sha256(("seed-vc-svc-v1-50-score-anchor-51383ef\n"+json.dumps(p,sort_keys=True,separators=(",",":"),ensure_ascii=False)).encode()).hexdigest()
        self.assertNotEqual(bridge.key(p),old)
        self.assertNotEqual(bridge.key(p),bridge.key(self.plan("yuyujie")))
        self.assertTrue(str(bridge.CACHE).endswith("/cache/SeedVC-portable-guide-v2-r1"))
        self.assertEqual(bridge.ENGINE,guide.ENGINE)
    def test_verified_marker_and_no_legacy_dependency(self):
        old=bridge.ROOT
        with tempfile.TemporaryDirectory() as d:
            bridge.ROOT=Path(d)
            try:
                root=bridge.ROOT;(root/"Installer").mkdir()
                g=root/"DafeiyuMCP/Voice/portable_guide.py";g.parent.mkdir(parents=True)
                g.write_bytes(b"fixture independent guide")
                digest=hashlib.sha256(g.read_bytes()).hexdigest()
                m={"portable_guide":{"path":"DafeiyuMCP/Voice/portable_guide.py","version":guide.GUIDE_VERSION,"engine":guide.ENGINE,"sha256":digest}}
                manifest=root/"Installer/model-manifest.json";manifest.write_text(json.dumps(m))
                self.assertFalse(bridge.experimental_verified("yuyujiang"))
                marker={"schema":1,"experimental":True,"engine":guide.ENGINE,"guide_version":guide.GUIDE_VERSION,
                        "manifest_sha256":hashlib.sha256(manifest.read_bytes()).hexdigest(),"guide_sha256":digest,
                        "voices":{"yuyujiang":True,"yuyujie":False}}
                (root/"singing-verified.json").write_text(json.dumps(marker))
                self.assertTrue(bridge.experimental_verified("yuyujiang"))
                self.assertFalse(bridge.experimental_verified("yuyujie"))
                g.write_bytes(b"tampered")
                self.assertFalse(bridge.experimental_verified("yuyujiang"))
            finally:bridge.ROOT=old
if __name__=="__main__":unittest.main()
