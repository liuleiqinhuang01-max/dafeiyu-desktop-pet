"""Bounded cancellable private Fishy speech controller."""
import io, json, os, re, subprocess, tempfile, time, wave
from pathlib import Path
from protocol import data_dir
from install_fishy import MANIFEST, verify_files, python_path
VOICES=("yuyujiang","yuyujie")
def validate_text(text):
    if not isinstance(text,str) or not 1<=len(text.strip())<=120 or not re.search(r"[\u4e00-\u9fff0-9]",text) or re.search(r"[\x00-\x1f\x7f]",text):
        raise ValueError("invalid_text")
    return text.strip()
class Speech:
    def __init__(self,worker):
        self.root=data_dir()/"Fishy";self.worker=worker;self.voice="yuyujiang"
        self.proc=None;self.file=None;self.deadline=0;self.error=None;self.checked={}
    def available(self,voice=None):
        voice=voice or self.voice
        if voice not in MANIFEST:return False
        # Full hashes are checked once per session per voice, not in audio tick.
        if voice not in self.checked:
            try:
                verify_files(self.root/"models"/f"dsh-vits-{voice}-v2",MANIFEST[voice])
                self.checked[voice]=python_path(self.root).is_file() and self.worker.is_file()
            except (OSError,ValueError):self.checked[voice]=False
        return self.checked[voice]
    def select(self,voice):
        if voice not in VOICES:raise ValueError("invalid_voice")
        if self.busy:raise ValueError("speech_busy")
        self.voice=voice
    @property
    def busy(self):return self.proc is not None or self.file is not None
    def start(self,text):
        text=validate_text(text)
        if self.busy:raise ValueError("speech_busy")
        if not self.available():raise ValueError("voice_unavailable")
        self.error=None
        # A private, transient WAV file allows Windows asynchronous playback and stop.
        with tempfile.NamedTemporaryFile(suffix=".wav",delete=False) as f:
            self.file=Path(f.name)
            try:
                self.proc=subprocess.Popen([str(python_path(self.root)),"-I",str(self.worker),self.voice],stdin=subprocess.PIPE,stdout=f,stderr=subprocess.DEVNULL,env={**os.environ,"DAFEIYU_FISHY_ROOT":str(self.root)},creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
                self.proc.stdin.write(text.encode("utf8"));self.proc.stdin.close()
                self.deadline=time.monotonic()+60
            except Exception:
                self.proc=None;f.close();self.file.unlink(missing_ok=True);self.file=None;raise
    def tick(self):
        if not self.busy:return
        if time.monotonic()>self.deadline:
            self.stop();self.error="speech_timeout";return
        if self.proc is None:return
        code=self.proc.poll()
        if code is None:return
        self.proc=None
        try:
            if code:raise ValueError("worker_failed")
            with wave.open(str(self.file),"rb") as w:
                if (w.getnchannels(),w.getsampwidth(),w.getframerate())!=(1,2,22050) or not 0<w.getnframes()<=22050*90:raise ValueError("invalid_wave")
                duration=w.getnframes()/22050
            import winsound
            winsound.PlaySound(str(self.file),winsound.SND_FILENAME|winsound.SND_ASYNC|winsound.SND_NODEFAULT)
            self.deadline=time.monotonic()+duration+.2
        except Exception:self.stop();self.error="speech_failed"
    def update(self):
        if self.proc is None and self.file is not None and time.monotonic()>=self.deadline:self.stop()
        else:self.tick()
    def stop(self):
        if self.proc:
            self.proc.kill()
            try:self.proc.wait(timeout=2)
            except subprocess.TimeoutExpired:pass
            self.proc=None
        if self.file is not None:
            try:
                import winsound
                winsound.PlaySound(None,0)
            except (ImportError,RuntimeError):pass
            try:self.file.unlink(missing_ok=True)
            except OSError:pass
            self.file=None
