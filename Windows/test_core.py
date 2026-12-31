import unittest,tempfile,plistlib
from pathlib import Path
from core import Library,Player,normalized
from mcp import handle
from release_version import PRODUCT_VERSION,windows_resource
S={"version":3,"source_sha256":"a"*64,"title":"原创测试音阶","bpm":120,"ppq":480,"length_ticks":960,"notes":[{"at":0,"ticks":480,"midi":60,"velocity":80},{"at":480,"ticks":480,"midi":62,"velocity":80}]}
class Output:
    def __init__(self):self.events=[]
    def note(self,p,v):self.events.append((p,v))
    def stop(self):self.events.append("stop")
class Tests(unittest.TestCase):
    def test_shared_release_version(self):
        repo=Path(__file__).resolve().parents[1]
        with (repo/"Info.plist").open("rb") as f: self.assertEqual(plistlib.load(f)["CFBundleShortVersionString"],PRODUCT_VERSION)
        self.assertIn(f"StringStruct('ProductVersion','{PRODUCT_VERSION}')",windows_resource())
    def test_library(self):
        with tempfile.TemporaryDirectory() as d:
            a=Library(d);key=a.save(S);self.assertEqual(a.save(S),key)
            b=Library(d);self.assertEqual(b.get(key),S);self.assertEqual(len(b.list()),1)
            with self.assertRaises(ValueError):b.get("../private")
            b.delete(key);self.assertEqual(b.list(),[])
    def test_invalid(self):
        for x in (dict(S,version=2),dict(S,bpm=True),dict(S,length_ticks=1),dict(S,source_sha256="wrong")):
            with self.assertRaises(ValueError):normalized(x)
    def test_playback(self):
        t=[0];out=Output();p=Player(out,lambda:t[0]);p.play("a",S,True);p.tick()
        self.assertEqual(p.active,{60:{0}});t[0]=.5;p.tick();self.assertIn((60,0),out.events);self.assertIn(62,p.active)
        t[0]=2;self.assertTrue(p.tick());self.assertIsNone(p.current)
        self.assertEqual(p.choose(["a","b"]),"b")
    def test_mcp(self):
        self.assertEqual(handle({"method":"initialize"})["protocolVersion"],"2024-11-05")
        result=handle({"method":"tools/call","params":{"name":"get_status"}},lambda n,a:{"ok":True})
        self.assertFalse(result["isError"])
        with self.assertRaises(ValueError):handle({"method":"tools/call","params":{"name":"shell"}})
if __name__=="__main__":unittest.main()
