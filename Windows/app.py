"""Windows desktop pet candidate. Run via python app.py."""
import argparse,ctypes,json,os,queue,sys,threading,time
from ctypes import wintypes as wt
from pathlib import Path
from multiprocessing.connection import Listener
try:
    import tkinter as tk
    from tkinter import filedialog,messagebox
except ImportError:tk=filedialog=messagebox=None
from core import Library, Player, normalized
from release_version import PRODUCT_VERSION,require_version
from behavior import Motion, Rect, PET
from desktop_win import DesktopWin, enable_dpi_awareness
from speech import Speech
from protocol import address, data_dir, read_key, MAX_LINE,validate_call,queued_request_is_current
from resources import ROOT,HERE,SCORES,PORTRAIT,read_public_scores,check_public_resources

def declare_winmm(dll):
    dll.midiOutOpen.argtypes=[ctypes.POINTER(ctypes.c_void_p),wt.UINT,ctypes.c_size_t,ctypes.c_size_t,wt.DWORD]
    dll.midiOutOpen.restype=wt.UINT
    for name in ("midiOutClose","midiOutReset"):
        fn=getattr(dll,name);fn.argtypes=[ctypes.c_void_p];fn.restype=wt.UINT
    dll.midiOutShortMsg.argtypes=[ctypes.c_void_p,wt.DWORD];dll.midiOutShortMsg.restype=wt.UINT
    dll.midiOutGetNumDevs.argtypes=[];dll.midiOutGetNumDevs.restype=wt.UINT
    return dll
class Midi:
    def __init__(self):
        if os.name!="nt":raise RuntimeError("WinMM only")
        self.dll=declare_winmm(ctypes.WinDLL("winmm"))
        self.handle=ctypes.c_void_p()
        code=self.dll.midiOutOpen(ctypes.byref(self.handle),0xffffffff,0,0,0)
        if code or not self.handle.value:raise RuntimeError("Windows MIDI unavailable: "+str(code))
        if self.dll.midiOutShortMsg(self.handle,0xc0):
            self.close();raise RuntimeError("Windows MIDI program unavailable")
    def close(self):
        if self.handle.value:self.stop();self.dll.midiOutClose(self.handle);self.handle=ctypes.c_void_p()
    def note(self,p,v):
        if self.handle.value:self.dll.midiOutShortMsg(self.handle,(0x90 if v else 0x80)|(p<<8)|(v<<16))
    def stop(self):
        if self.handle.value:self.dll.midiOutReset(self.handle)

def capabilities(public_status=None):
    present=False
    if os.name=="nt":
        try:present=declare_winmm(ctypes.WinDLL("winmm")).midiOutGetNumDevs()>0
        except OSError:pass
    return {**(check_public_resources() if public_status is None else public_status),"windows":os.name=="nt","tk_importable":tk is not None,
            "piano_device_detected":present,"piano":present,"mcp":True,
            "singing":False,"humming":False,"speech":False,"system_audio_follow":False,
            "desktop_edge_preview":os.name=="nt","optional_voice":"Fishy 需单独许可安装；Seed-VC未移植"}

class Pet:
    def __init__(self,root):
        self.root=root; self.root.withdraw(); self.root.title(f"桌面大肥鱼 {PRODUCT_VERSION}（预览）"); self.root.overrideredirect(True)
        self.root.attributes("-topmost",True); self.root.geometry("310x280+40+40")
        self.root.configure(bg="#102a43"); self.root.protocol("WM_DELETE_WINDOW",self.close)
        self.public_status=check_public_resources()
        self.lib=Library(data_dir()/"scores");self.songs,bad=read_public_scores()
        if bad:raise RuntimeError("Missing or invalid reviewed scores: "+", ".join(bad))
        self.speech=Speech(ROOT/"fishy_worker.py");self.player=Player(Midi())
        self.requests=queue.Queue(maxsize=8);self.enabled=False;self.control_epoch=0
        self.motion=Motion();self.desktop=DesktopWin(root)
        self.snapshot=None;self.snapshot_at=0.;self.move_at=0.;self.view=None;self.view_side=None;self.last_rect=None
        self.interacting=False;self.dragging=False
        self.full=tk.Frame(root,bg="#102a43")
        self.canvas=tk.Canvas(self.full,width=310,height=220,bg="#102a43",highlightthickness=0)
        self.canvas.pack()
        self.portrait=None
        if PORTRAIT.is_file():
            try:
                image=tk.PhotoImage(file=str(PORTRAIT))
                factor=max(1,(max(image.width(),image.height())+184)//185)
                self.portrait=image.subsample(factor,factor)
                self.canvas.create_image(155,85,image=self.portrait)
            except tk.TclError: self.portrait=None
        if self.portrait is None:
            self.canvas.create_oval(80,18,230,165,fill="#86d9f7",outline="")
            self.canvas.create_polygon(226,93,271,52,280,112,outline="",fill="#86d9f7")
            self.canvas.create_oval(115,55,130,75,fill="#173b64",outline="")
            self.canvas.create_oval(177,55,192,75,fill="#173b64",outline="")
            self.canvas.create_arc(137,75,170,100,start=190,extent=160,style="arc",width=3)
        self.keys=[]
        for i in range(24):
            self.keys.append(self.canvas.create_rectangle(12+i*12,170,24+i*12,207,fill="#f4f9ff",outline="#102a43"))
        self.label=tk.Label(self.full,text="待机",fg="white",bg="#102a43");self.label.pack()
        bar=tk.Frame(self.full,bg="#102a43");bar.pack()
        for name,fn in [("点歌",self.menu),("随机",self.random_show),("停止",lambda:self.player.stop()),("收起",self.hide),("退出",self.close)]:
            tk.Button(bar,text=name,command=fn).pack(side="left")
        self.edge=tk.Canvas(root,bg="#102a43",highlightthickness=1,highlightbackground="#86d9f7")
        self.edge.bind("<Button-1>",self.recall);self.edge.bind("<Button-3>",self.menu)
        self.canvas.bind("<Button-1>",self.drag_start);self.canvas.bind("<B1-Motion>",self.drag)
        self.canvas.bind("<ButtonRelease-1>",self.drag_end);self.canvas.bind("<Button-3>",self.menu)
        self.root.update_idletasks()
        self.snapshot=self.desktop.snap()
        self.show(*self.motion.hide(self.snapshot,time.monotonic()))
        self.root.deiconify();self.root.update_idletasks()
        self.desktop.place(self.motion.rect)
        self.root.after(15,self.update)
    def show(self,mode,rect,side):
        if mode!=self.view or side!=self.view_side or (self.last_rect is not None and (rect.w,rect.h)!=(self.last_rect.w,self.last_rect.h)):
            self.full.pack_forget();self.edge.pack_forget()
            if mode=="full":self.full.pack(fill="both",expand=True)
            else:
                self.edge.configure(width=rect.w,height=rect.h);self.edge.delete("all")
                if mode=="peek" and self.portrait:
                    # Partial portrait clipped by edge panel; works at internal
                    # monitor boundaries without revealing a window on the next screen.
                    px=rect.w*.38 if side=="left" else rect.w*.62
                    self.edge.create_image(px,72,image=self.portrait)
                elif mode=="peek":
                    self.edge.create_oval(0,12,rect.w,110,fill="#86d9f7",outline="")
                    self.edge.create_text(rect.w/2,rect.h/2,text="鲸",font=("TkDefaultFont",18),fill="#173b64")
                else:
                    self.edge.create_text(rect.w/2,rect.h*.38,text="鲸",fill="#a6e9ff")
                    self.edge.create_text(rect.w/2,rect.h*.72,text="›" if side=="left" else "‹",fill="white")
                self.edge.pack(fill="both",expand=True)
            self.root.geometry(f"{rect.w}x{rect.h}");self.root.update_idletasks()
            self.view=mode;self.view_side=side
        if rect!=self.last_rect:
            if not self.desktop.place(rect):
                # A failed native placement must not launch an excursion.
                self.motion.enabled=False
            self.last_rect=rect
    def fresh_snapshot(self):
        self.snapshot=self.desktop.snap();self.snapshot_at=time.monotonic()
        return self.snapshot
    def recall(self,event=None):
        if event is not None:self.dragging=False
        self.show(*self.motion.expose(self.fresh_snapshot(),time.monotonic()))
    def hide(self):
        self.dragging=False
        self.show(*self.motion.hide(self.fresh_snapshot(),time.monotonic()))
    def toggle_roam(self):
        self.motion.enabled=not self.motion.enabled
        if not self.motion.enabled and self.motion.state!="manual":self.hide()
    def drag_start(self,e):
        self.dragging=True
        current=self.motion.rect
        self.drag_origin=(e.x_root-current.x,e.y_root-current.y)
        self.motion.manual_at(current,self.fresh_snapshot(),time.monotonic())
    def drag(self,e):
        x,y=self.drag_origin;d=self.desktop.snap((e.x_root,e.y_root))
        work=d.work
        r=Rect(max(work.x,min(e.x_root-x,work.right-PET[0])),
               max(work.y,min(e.y_root-y,work.bottom-PET[1])),*PET)
        self.motion.manual_at(r,d,time.monotonic());self.snapshot=d
        self.show("full",r,self.motion.side)
    def drag_end(self,event):
        self.dragging=False;self.motion.hold(time.monotonic())
    def motion_tick(self):
        now=time.monotonic()
        if now>=self.snapshot_at+.2:self.fresh_snapshot()
        if now>=self.move_at+.06:
            self.move_at=now
            cmd=self.motion.tick(self.snapshot,now,busy=bool(self.player.current or self.player.random or self.speech.busy),
                                 interacting=self.interacting or self.dragging)
            if cmd:self.show(*cmd)
    def play(self,key):
        self.speech.stop()
        if key in self.songs:self.player.play(key,self.songs[key])
        else:self.player.play(key,self.lib.get(key),True)
    def random_show(self):
        self.speech.stop(); self.player.random=True; key=self.player.choose(list(self.songs)+[s["library_id"] for s in self.lib.list()])
        if key:self.play(key)
        else:self.player.random=False
    def menu(self,event=None):
        self.motion.hold(time.monotonic())
        m=tk.Menu(self.root,tearoff=False)
        if self.motion.state!="manual":m.add_command(label="召回大肥鱼",command=self.recall)
        else:m.add_command(label="收起到屏幕边缘",command=self.hide)
        m.add_command(label="关闭自动游走" if self.motion.enabled else "开启自动游走",command=self.toggle_roam)
        for k,s in self.songs.items():m.add_command(label=s["title"],command=lambda k=k:self.manual(k))
        private=tk.Menu(m,tearoff=False)
        for s in self.lib.list():
            k=s["library_id"]; private.add_command(label=s["title"],command=lambda k=k:self.manual(k))
        m.add_cascade(label="我的乐谱",menu=private)
        m.add_command(label="导入我的 v3 JSON",command=self.import_file)
        m.add_command(label="关闭本机 MCP" if self.enabled else "开启本机 MCP",command=self.toggle)
        m.add_command(label="能力检查",command=self.ability_info)
        for voice in ("yuyujiang","yuyujie"):
            m.add_command(label="说话音色："+voice,command=lambda v=voice:self.speech.select(v))
        m.add_command(label="下一首",command=self.random_show)
        m.add_command(label="停止钢琴",command=lambda:self.player.stop())
        m.add_command(label="退出",command=self.close)
        self.interacting=True
        def closed(_=None):
            self.interacting=False
            self.motion.hold(time.monotonic())
        m.bind("<Unmap>",closed,add="+")
        try:m.tk_popup(self.root.winfo_pointerx(),self.root.winfo_pointery())
        except tk.TclError:closed()
    def manual(self,k):self.player.random=False;self.play(k)
    def ability_info(self):
        self.interacting=True
        try:messagebox.showinfo("能力",json.dumps(self.status()["capabilities"],ensure_ascii=False,indent=2))
        finally:self.interacting=False;self.motion.hold(time.monotonic())
    def import_file(self):
        self.interacting=True
        try:p=filedialog.askopenfilename(filetypes=[("v3 乐谱","*.json")])
        finally:self.interacting=False; self.motion.hold(time.monotonic())
        if p:
            try:
                if Path(p).stat().st_size>384*1024:raise ValueError("文件过大")
                self.lib.save(json.loads(Path(p).read_text(encoding="utf8")))
            except Exception as e:messagebox.showerror("乐谱无效",str(e))
    def toggle(self):
        self.control_epoch+=1
        if self.enabled:self.enabled=False;return
        self.enabled=True
        if not getattr(self,"server_started",False):
            self.server_started=True;threading.Thread(target=self.serve,daemon=True).start()
    def serve(self):
        try:
            with Listener(address(),family="AF_PIPE",authkey=read_key(create=True)) as srv:
                while True:
                    try:
                        with srv.accept() as conn:
                            epoch=self.control_epoch
                            if not conn.poll(2):continue
                            if not self.enabled:
                                conn.send_bytes(b'{"ok":false,"error":"control_disabled"}');continue
                            req=json.loads(conn.recv_bytes(MAX_LINE));answer=queue.Queue(maxsize=1)
                            self.requests.put((req,answer,time.monotonic()+2,epoch),timeout=1)
                            conn.send_bytes(json.dumps(answer.get(timeout=3),ensure_ascii=False).encode())
                    except (Exception,):continue
        except Exception:self.server_started=False;self.enabled=False
    def status(self):
        return {"playback":"playing" if self.player.current else "idle","song_id":self.player.current[0] if self.player.current else None,
                "random_show":self.player.random,"desktop_state":self.motion.state,"auto_roam":self.motion.enabled,"capabilities":{**capabilities(self.public_status),"speech":self.speech.available()},"control_enabled":self.enabled,"speech_voice":self.speech.voice,"speech_busy":self.speech.busy,"speech_error":self.speech.error}
    def dispatch(self,req):
        if not self.enabled:raise ValueError("control_disabled")
        if not isinstance(req,dict) or set(req)-{"name","arguments"}:raise ValueError("invalid request")
        name=req.get("name");a=validate_call(name,req.get("arguments",{}))
        if name=="get_status":return self.status()
        if name=="speak_text":
            if self.player.current or self.player.random:raise ValueError("piano_busy")
            self.speech.start(a["text"]);return {"phase":"accepted","speech_busy":True}
        if name=="stop_speaking":self.speech.stop();return {"phase":"stopped"}
        if name=="set_speech_voice":self.speech.select(a["voice"]);return {"voice":self.speech.voice}
        if name=="list_songs":return [{"id":k,"title":s["title"]} for k,s in self.songs.items()]
        if name=="list_saved_scores":return self.lib.list()
        if name=="import_score":return {"library_id":self.lib.save(a["score"])}
        if name=="delete_saved_score":self.lib.delete(a["library_id"]);return {}
        if name in ("play_song","play_saved_score"):
            k=a["song_id"] if name=="play_song" else a["library_id"]
            if name=="play_song" and k not in self.songs:raise ValueError("unknown_song")
            if name=="play_saved_score":self.lib.get(k)
            self.manual(k);return self.status()
        if name=="start_random_show":
            requested=a.get("mode","mixed")
            self.random_show();return {**self.status(),"requested_mode":requested,"effective_mode":"piano","degraded":requested!="piano"}
        if name=="skip_playback":
            if self.player.random:self.random_show()
            else:self.player.stop()
            return self.status()
        if name=="stop_playback":self.player.stop();return self.status()
        raise ValueError("unknown_command")
    def update(self):
        self.speech.update()
        if self.player.tick() and self.player.random:self.random_show()
        self.label.config(text=self.player.current[1] if self.player.current else "待机")
        active={p%24 for p in self.player.active}
        for i,key in enumerate(self.keys):self.canvas.itemconfigure(key,fill="#80e3cb" if i in active else "#f4f9ff")
        for _ in range(8):
            try:req,answer,deadline,epoch=self.requests.get_nowait()
            except queue.Empty:break
            try:
                if not queued_request_is_current(deadline,epoch,self.control_epoch,self.enabled,time.monotonic()):raise ValueError("expired_request")
                answer.put({"ok":True,"result":self.dispatch(req)})
            except Exception as e:answer.put({"ok":False,"error":str(e)[:160]})
        self.motion_tick()
        self.root.after(15,self.update)
    def close(self):
        self.enabled=False;self.control_epoch+=1
        self.speech.stop();self.player.stop();self.player.output.close();self.root.destroy()

def main():
    parser=argparse.ArgumentParser(description="桌面大肥鱼 Windows 6.7 本机预览")
    options=parser.add_mutually_exclusive_group()
    options.add_argument("--version",action="store_true")
    options.add_argument("--check",action="store_true",help="离线检查公版资产和系统能力，不打开桌宠、不读私谱、不下载")
    parser.add_argument("--report",type=Path,help="仅配合 --check，保存 JSON 到新的本地文件")
    args=parser.parse_args()
    if args.report and not args.check:parser.error("--report requires --check")
    if args.version:print(require_version());return
    if args.check:
        result=capabilities();doc=json.dumps(result,ensure_ascii=False)
        if args.report:
            with args.report.open("x",encoding="utf-8") as f:f.write(doc+"\n")
        if sys.stdout is not None:print(doc)
        if not result["required_resources_ready"] or not result["tk_importable"]:raise SystemExit(2)
        return
    if os.name!="nt":raise SystemExit("桌宠音频入口需要 Windows；跨平台测试使用 test_core.py")
    if tk is None:raise SystemExit("Python Tcl/Tk missing")
    info=check_public_resources()
    if not info["required_resources_ready"]:
        root=tk.Tk();root.withdraw();messagebox.showerror("应用文件缺失",json.dumps(info,ensure_ascii=False,indent=2));root.destroy();raise SystemExit(2)
    # Per-session mutex; correctly close the 64-bit handle on every exit path.
    kernel=ctypes.WinDLL("kernel32",use_last_error=True)
    kernel.CreateMutexW.argtypes=[ctypes.c_void_p,wt.BOOL,wt.LPCWSTR];kernel.CreateMutexW.restype=ctypes.c_void_p
    kernel.CloseHandle.argtypes=[ctypes.c_void_p];kernel.CloseHandle.restype=wt.BOOL
    ctypes.set_last_error(0)
    mutex=kernel.CreateMutexW(None,False,"Local\\DafeiyuWindowsPet")
    if not mutex:raise SystemExit("Unable to create Windows session mutex")
    already_exists=ctypes.get_last_error()==183
    try:
        if already_exists:return
        enable_dpi_awareness()
        root=tk.Tk()
        try:Pet(root)
        except (RuntimeError,OSError,ValueError) as e:messagebox.showerror("初始化失败",str(e));root.destroy();raise SystemExit(2)
        root.mainloop()
    finally:kernel.CloseHandle(mutex)
if __name__=="__main__":main()
