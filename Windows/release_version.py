"""The app release version is shared by both desktop platforms."""
import sys,re
from pathlib import Path

ROOT = Path(getattr(sys, "_MEIPASS", Path(__file__).resolve().parents[1]))
def read_product_version(root):
    value=(root/"VERSION").read_text(encoding="utf-8").strip()
    if not re.fullmatch(r"[0-9]{1,5}(?:\.[0-9]{1,5}){0,3}",value) or any(int(n)>65535 for n in value.split(".")):
        raise ValueError("invalid product release version")
    return value
try:
    PRODUCT_VERSION=read_product_version(ROOT)
    VERSION_ERROR=None
except (OSError,ValueError):
    PRODUCT_VERSION=None
    VERSION_ERROR="missing_or_invalid_VERSION"
def require_version():
    if PRODUCT_VERSION is None:raise ValueError(VERSION_ERROR)
    return PRODUCT_VERSION

def windows_resource():
    version = [int(n) for n in require_version().split(".")]
    if not 1 <= len(version) <= 4 or any(not 0 <= n <= 65535 for n in version):
        raise ValueError("invalid product release version")
    numeric = tuple(version + [0] * (4 - len(version)))
    return f"""VSVersionInfo(
 ffi=FixedFileInfo(filevers={numeric}, prodvers={numeric}, mask=0x3f, flags=0x0, OS=0x40004, fileType=0x1, subtype=0x0, date=(0,0)),
 kids=[StringFileInfo([StringTable('040904B0',[StringStruct('ProductName','Dafeiyu Desktop Music Companion'),StringStruct('FileVersion','{PRODUCT_VERSION}'),StringStruct('ProductVersion','{PRODUCT_VERSION}'),StringStruct('FileDescription','Dafeiyu Windows Preview')])]),VarFileInfo([VarStruct('Translation',[1033,1200])])])"""

if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--write-pe":
        p=Path(sys.argv[2]);p.parent.mkdir(parents=True,exist_ok=True);p.write_text(windows_resource(),encoding="utf-8")
    else:
        print(require_version())
