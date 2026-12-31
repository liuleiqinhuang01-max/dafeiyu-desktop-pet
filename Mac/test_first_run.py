"""Synthetic clean-home/source staging tests: no models, no network/install."""
import json,os,subprocess,sys,tempfile,unittest
from pathlib import Path
from runtime_template import BASE,FILES,SERVER,stage
class Tests(unittest.TestCase):
    def test_materialize_allowlist(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder);source=path/"code";source.mkdir()
            for name in FILES:
                f=source/name;f.parent.mkdir(parents=True,exist_ok=True);f.write_text("6.7\n" if name=="VERSION" else "fixture")
            for name in ["Fishy/models/private.onnx","Fishy/hum-bank/private.wav","work/recording.wav","private/score.json",".env","private/secret.txt","DafeiyuMCP/构建/codex.toml"]:
                f=source/name;f.parent.mkdir(parents=True,exist_ok=True);f.write_text("private dummy")
            bridge=source/SERVER;bridge.write_bytes(b"fixture")
            dest=path/"runtime";stage(source,dest,bridge)
            found={str(p.relative_to(dest)) for p in dest.rglob("*") if p.is_file()}
            self.assertEqual(found,set(FILES)|{SERVER,"runtime-files.json"})
            self.assertEqual((dest/"Fishy/say").stat().st_mode&0o777,0o700)
            self.assertEqual((dest/"runtime-files.json").stat().st_mode&0o777,0o600)
            stage(source,dest,bridge) # idempotent
            (dest/"Fishy/synth.py").write_text("user changed")
            with self.assertRaises(ValueError):stage(source,dest,bridge)
            self.assertEqual((dest/"Fishy/synth.py").read_text(),"user changed")
    def test_source_check_is_read_only(self):
        with tempfile.TemporaryDirectory() as folder:
            home=Path(folder)
            env={**os.environ,"HOME":str(home)}
            result=subprocess.run([sys.executable,"-B",str(BASE/"Installer/install_voice.py"),"--check"],env=env,capture_output=True,text=True,check=True)
            state=json.loads(result.stdout)
            self.assertFalse(state["singing_ready"]);self.assertFalse(any(state["speech_ready"].values()));self.assertFalse(any(state["experimental_singing_ready"].values()));self.assertFalse(any(state["experimental_singing_eligible"].values()))
            self.assertFalse(any(state["humming_files"].values()))
            self.assertEqual(list(home.iterdir()),[])
    def test_manifest_public_only(self):
        manifest=json.loads((BASE/"Installer/model-manifest.json").read_text())
        self.assertNotIn("guide",manifest)
        spec=manifest["portable_guide"]
        self.assertTrue(spec["experimental"])
        self.assertEqual(spec["path"],"DafeiyuMCP/Voice/portable_guide.py")
        import hashlib
        self.assertEqual(spec["sha256"],hashlib.sha256((BASE/spec["path"]).read_bytes()).hexdigest())
        self.assertIn(spec["path"],FILES)
        for legacy in ["DafeiyuMCP/Voice/realtime.py","DafeiyuMCP/Voice/sing.py","DafeiyuMCP/Voice/prepare_units.py","Tune/yu01.py"]:
            self.assertNotIn(legacy,FILES)
        self.assertEqual(set(manifest["fishy"]),{"yuyujiang","yuyujie"})
        self.assertTrue(all(len(items)==7 for items in manifest["fishy"].values()))
if __name__=="__main__":unittest.main()
