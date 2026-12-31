import hashlib, tempfile,unittest
from pathlib import Path
from install_fishy import MANIFEST,verify_files
from speech import validate_text
from mcp import handle
class SpeechTests(unittest.TestCase):
    def test_text(self):
        self.assertEqual(validate_text(" 你好 "), "你好")
        for s in ("","abc","你好\n世界","鱼"*121,None):
            with self.assertRaises(ValueError):validate_text(s)
    def test_manifest(self):
        self.assertEqual(set(MANIFEST),{"yuyujiang","yuyujie"})
        self.assertTrue(all(len(v["files"])==7 for v in MANIFEST.values()))
    def test_sha(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d);f=p/"a";f.write_bytes(b"a")
            s={"files":{"a":{"size":1,"sha256":hashlib.sha256(b"a").hexdigest()}}}
            verify_files(p,s);f.write_bytes(b"b")
            with self.assertRaises(ValueError):verify_files(p,s)
    def test_tools(self):
        r=handle({"method":"tools/list"})
        self.assertTrue({"speak_text","stop_speaking","set_speech_voice"}<={v["name"] for v in r["tools"]})
if __name__=="__main__":unittest.main()
