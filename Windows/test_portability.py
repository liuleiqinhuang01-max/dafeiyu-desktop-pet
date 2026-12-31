"""Synthetic local fixtures, no private data, Windows APIs, installer or build run."""
import ctypes,hashlib,io,json,os,re,subprocess,sys,tarfile,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
from app import declare_winmm,Pet
from core import normalized
from install_fishy import extract_checked_archive
from mcp import handle,bounded_messages
from protocol import MAX_LINE,validate_call,read_key,queued_request_is_current
from release_version import PRODUCT_VERSION,read_product_version,windows_resource
from resources import PUBLIC_SCORE_IDS,read_public_scores,check_public_resources,SCORES

class PortabilityTests(unittest.TestCase):
    def test_public_assets_and_build_whitelist(self):
        manifest=check_public_resources()
        self.assertTrue(manifest["required_resources_ready"],manifest)
        self.assertEqual(manifest["public_score_count"],30)
        script=Path(__file__).with_name("build.ps1").read_text()
        ids=re.findall(r'"([^"]+)"',re.search(r'\$scores = @\((.*?)\)',script).group(1))
        self.assertEqual(tuple(ids),PUBLIC_SCORE_IDS)
        self.assertIn('--version-file build/version-info.txt',script)
        self.assertIn('../Assets/Whale.png;.',script)
    def test_public_whitelist_and_missing(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);name=PUBLIC_SCORE_IDS[0];raw=(SCORES/(name+".json")).read_bytes()
            (root/(name+".json")).write_bytes(raw)
            (root/"not-in-public-manifest.json").write_bytes(raw)
            data,bad=read_public_scores(root)
            self.assertEqual(set(data),{name});self.assertEqual(len(bad),29)
            status=check_public_resources(root,root/"missing.png",root)
            self.assertFalse(status["required_resources_ready"]);self.assertFalse(status["portrait_asset"])
            self.assertIn("fishy_worker.py",status["missing_or_invalid_resources"])
    def test_minimum_duration(self):
        s={"title":"fixture","notes":[{"time":0,"duration":.5,"pitch":60,"velocity":70}],"minimumDuration":2}
        self.assertEqual(normalized(s,False)[2],2)
        for duration in (False,-1,float("nan")):
            with self.assertRaises(ValueError):normalized(dict(s,minimumDuration=duration),False)
        with self.assertRaises(ValueError):normalized(dict(s,notes=[None]),False)
    def test_mcp_version_and_protocol(self):
        r=handle({"method":"initialize"})
        self.assertEqual(r["serverInfo"]["version"],PRODUCT_VERSION)
        self.assertEqual(r["protocolVersion"],"2024-11-05")
        nums=[int(n) for n in PRODUCT_VERSION.split(".")];numeric=tuple(nums+[0]*(4-len(nums)))
        self.assertIn(f"filevers={numeric}",windows_resource())
        self.assertIn(f"prodvers={numeric}",windows_resource())
    def test_version_file_missing_and_invalid(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            with self.assertRaises(OSError):read_product_version(root)
            for value in ("garbage","65536.0","-1","1.2.3.4.5"):
                (root/"VERSION").write_text(value)
                with self.assertRaises(ValueError):read_product_version(root)
            (root/"VERSION").write_text("6.7\n")
            self.assertEqual(read_product_version(root),"6.7")
    def test_capability_schema_no_false_vocal(self):
        r=handle({"method":"tools/list"})
        mode=next(x for x in r["tools"] if x["name"]=="start_random_show")["inputSchema"]
        self.assertEqual(mode["properties"]["mode"]["enum"],["mixed","piano"])
        self.assertNotIn("mode",mode["required"])
        self.assertEqual(validate_call("start_random_show",{}),{})
        for name,args in (("speak_text",{}),("play_saved_score",{"library_id":"../"}),("start_random_show",{"mode":"vocal"}),("get_status",{"extra":True})):
            with self.assertRaises(ValueError):validate_call(name,args)
    def test_pipe_dispatch_enforces_control_and_schema(self):
        class Fake:
            enabled=False
            def status(self):return {}
            def random_show(self):self.random_called=True
            random_called=False
        f=Fake()
        with self.assertRaisesRegex(ValueError,"control_disabled"):Pet.dispatch(f,{"name":"start_random_show"})
        f.enabled=True
        with self.assertRaises(ValueError):Pet.dispatch(f,{"name":"start_random_show","arguments":{"mode":"vocal"}})
        self.assertFalse(f.random_called)
        r=Pet.dispatch(f,{"name":"start_random_show","arguments":{"mode":"mixed"}})
        self.assertTrue(f.random_called);self.assertEqual(r["effective_mode"],"piano");self.assertTrue(r["degraded"])
    def test_revoked_queued_request(self):
        self.assertTrue(queued_request_is_current(10,2,2,True,9))
        self.assertFalse(queued_request_is_current(10,2,3,True,9))
        self.assertFalse(queued_request_is_current(10,2,2,False,9))
        self.assertFalse(queued_request_is_current(10,2,2,True,11))
    def test_bounded_stdio_discards_oversized_suffix(self):
        raw=b"x"*(MAX_LINE+3)+b'{"fake":true}\n'+b'{"method":"ping"}\n'
        self.assertEqual(list(bounded_messages(io.BytesIO(raw))),[b'{"method":"ping"}\n'])
    def test_read_token_no_creation(self):
        with tempfile.TemporaryDirectory() as d,patch.dict(os.environ,{"LOCALAPPDATA":d}):
            with self.assertRaises(ValueError):read_key(False)
            self.assertFalse((Path(d)/"DafeiyuWindows").exists())
            token=read_key(True);self.assertEqual(len(token),32)
            self.assertEqual(read_key(False),token)
    def fixture_archive(self,path,member="model/a",kind="file",directory=True):
        with tarfile.open(path,"w:bz2") as tar:
            if directory:
                entry=tarfile.TarInfo("model/");entry.type=tarfile.DIRTYPE;tar.addfile(entry)
            entry=tarfile.TarInfo(member)
            if kind=="file":entry.size=1;tar.addfile(entry,io.BytesIO(b"a"))
            else:entry.type=tarfile.SYMTYPE;entry.linkname="../outside";tar.addfile(entry)
    def test_archive_normal_root_directory(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);stage=root/"stage";stage.mkdir();archive=root/"a.tar.bz2"
            self.fixture_archive(archive)
            spec={"files":{"a":{"size":1,"sha256":hashlib.sha256(b"a").hexdigest()}}}
            extract_checked_archive(archive,stage,"model",spec)
            self.assertEqual((stage/"a").read_bytes(),b"a")
    def test_archive_rejects_path_and_symlink(self):
        for member,kind in (("model/../a","file"),("model/a","symlink"),("model/other","file")):
            with tempfile.TemporaryDirectory() as d:
                root=Path(d);stage=root/"stage";stage.mkdir();archive=root/"a.tar.bz2"
                self.fixture_archive(archive,member,kind)
                spec={"files":{"a":{"size":1,"sha256":hashlib.sha256(b"a").hexdigest()}}}
                with self.assertRaises(ValueError):extract_checked_archive(archive,stage,"model",spec)
                self.assertEqual(list(stage.iterdir()),[])
    def test_winmm_native_pointer_declarations(self):
        class Fn:pass
        class Dll:pass
        dll=Dll()
        for name in ("midiOutOpen","midiOutShortMsg","midiOutClose","midiOutReset","midiOutGetNumDevs"):setattr(dll,name,Fn())
        declare_winmm(dll)
        self.assertEqual(dll.midiOutOpen.argtypes[0],ctypes.POINTER(ctypes.c_void_p))
        self.assertEqual(dll.midiOutOpen.argtypes[2],ctypes.c_size_t)
        self.assertEqual(dll.midiOutClose.argtypes,[ctypes.c_void_p])
    def test_cli_preflight_no_product_launch(self):
        cwd=Path(__file__).resolve().parent
        p=subprocess.run([sys.executable,"-B","app.py","--check"],cwd=cwd,capture_output=True,check=True,text=True)
        self.assertTrue(json.loads(p.stdout)["required_resources_ready"])
        p=subprocess.run([sys.executable,"-B","mcp.py","--version"],cwd=cwd,capture_output=True,check=True,text=True)
        self.assertEqual(p.stdout.strip(),PRODUCT_VERSION)
if __name__=="__main__":unittest.main()
