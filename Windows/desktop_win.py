"""Win32 work area and visible window rectangles only; no titles, pixels,
screenshots, key contents, clipboard, or network. Fail closed for excursions."""
import ctypes,os
from ctypes import wintypes as wt
from behavior import Rect,Desktop

def enable_dpi_awareness():
    if os.name!="nt":return
    try:
        # Keep native and Tk coordinates in the same physical coordinate space.
        fn=ctypes.WinDLL("user32").SetProcessDpiAwarenessContext;fn.argtypes=[ctypes.c_void_p];fn.restype=wt.BOOL
        if fn(ctypes.c_void_p(-4)):return
    except (OSError,AttributeError):pass
    try:
        fn=ctypes.WinDLL("shcore").SetProcessDpiAwareness;fn.argtypes=[ctypes.c_int];fn.restype=ctypes.c_long
        fn(2)
    except (OSError,AttributeError):pass

if os.name=="nt":
    class MONITORINFO(ctypes.Structure):
        _fields_=[("cbSize",wt.DWORD),("rcMonitor",wt.RECT),("rcWork",wt.RECT),("dwFlags",wt.DWORD)]
    class LASTINPUTINFO(ctypes.Structure):
        _fields_=[("cbSize",wt.UINT),("dwTime",wt.DWORD)]
    CALLBACK=ctypes.WINFUNCTYPE(wt.BOOL,wt.HWND,wt.LPARAM)

def rect(value):return Rect(value.left,value.top,value.right-value.left,value.bottom-value.top)

class DesktopWin:
    def __init__(self,root):
        self.root=root;self.cached=None
        if os.name!="nt":raise RuntimeError("Win32 desktop geometry only")
        self.u=ctypes.WinDLL("user32",use_last_error=True)
        self.k=ctypes.WinDLL("kernel32",use_last_error=True)
        self.u.GetAncestor.argtypes=[wt.HWND,wt.UINT];self.u.GetAncestor.restype=wt.HWND
        self.u.MonitorFromWindow.argtypes=[wt.HWND,wt.DWORD];self.u.MonitorFromWindow.restype=wt.HANDLE
        self.u.MonitorFromPoint.argtypes=[wt.POINT,wt.DWORD];self.u.MonitorFromPoint.restype=wt.HANDLE
        self.u.GetMonitorInfoW.argtypes=[wt.HANDLE,ctypes.POINTER(MONITORINFO)];self.u.GetMonitorInfoW.restype=wt.BOOL
        self.u.GetWindowRect.argtypes=[wt.HWND,ctypes.POINTER(wt.RECT)];self.u.GetWindowRect.restype=wt.BOOL
        self.u.EnumWindows.argtypes=[CALLBACK,wt.LPARAM];self.u.EnumWindows.restype=wt.BOOL
        self.u.IsWindowVisible.argtypes=[wt.HWND];self.u.IsWindowVisible.restype=wt.BOOL
        self.u.IsIconic.argtypes=[wt.HWND];self.u.IsIconic.restype=wt.BOOL
        self.u.GetClassNameW.argtypes=[wt.HWND,wt.LPWSTR,ctypes.c_int];self.u.GetClassNameW.restype=ctypes.c_int
        for name in ("GetShellWindow","GetDesktopWindow"):
            fn=getattr(self.u,name);fn.argtypes=[];fn.restype=wt.HWND
        self.u.GetLastInputInfo.argtypes=[ctypes.POINTER(LASTINPUTINFO)];self.u.GetLastInputInfo.restype=wt.BOOL
        self.k.GetTickCount.argtypes=[];self.k.GetTickCount.restype=wt.DWORD
        self.u.SetWindowPos.argtypes=[wt.HWND,wt.HWND,ctypes.c_int,ctypes.c_int,ctypes.c_int,ctypes.c_int,wt.UINT];self.u.SetWindowPos.restype=wt.BOOL
        self.u.GetCursorPos.argtypes=[ctypes.POINTER(wt.POINT)];self.u.GetCursorPos.restype=wt.BOOL
        try:
            self.d=ctypes.WinDLL("dwmapi")
            self.d.DwmGetWindowAttribute.argtypes=[wt.HWND,wt.DWORD,ctypes.c_void_p,wt.DWORD]
            self.d.DwmGetWindowAttribute.restype=ctypes.c_long
        except OSError:self.d=None
    def hwnd(self):
        h=self.root.winfo_id()
        return self.u.GetAncestor(h,2) or h
    def snap(self,point=None):
        hwnd=self.hwnd()
        info=MONITORINFO();info.cbSize=ctypes.sizeof(info)
        mon=self.u.MonitorFromPoint(wt.POINT(*point),2) if point else self.u.MonitorFromWindow(hwnd,2)
        if not mon or not self.u.GetMonitorInfoW(mon,ctypes.byref(info)):
            work=self.cached.work if self.cached else Rect(0,0,self.root.winfo_screenwidth(),self.root.winfo_screenheight())
            return Desktop(work,(),0,False)
        work=rect(info.rcWork)
        obstacles=[];unknown=[False]
        shells={self.u.GetShellWindow(),self.u.GetDesktopWindow(),hwnd,self.root.winfo_id()}
        def visit(h,_):
            if h in shells or self.u.GetAncestor(h,2)==hwnd:return True
            if not self.u.IsWindowVisible(h) or self.u.IsIconic(h):return True
            name=ctypes.create_unicode_buffer(128)
            if not self.u.GetClassNameW(h,name,len(name)):unknown[0]=True;return True
            # Desktop background and taskbar only. Other app overlays remain obstacles.
            if name.value in {"Progman","WorkerW","Shell_TrayWnd","Shell_SecondaryTrayWnd"}:return True
            if self.d is not None:
                cloaked=wt.DWORD()
                if self.d.DwmGetWindowAttribute(h,14,ctypes.byref(cloaked),ctypes.sizeof(cloaked))==0 and cloaked.value:return True
            bound=wt.RECT()
            if not self.u.GetWindowRect(h,ctypes.byref(bound)):unknown[0]=True;return True
            r=rect(bound)
            if r.w>0 and r.h>0 and r.intersects(work):obstacles.append(r.expanded(8))
            return True
        cb=CALLBACK(visit)
        if not self.u.EnumWindows(cb,0):unknown[0]=True
        last=LASTINPUTINFO();last.cbSize=ctypes.sizeof(last)
        idle=((self.k.GetTickCount()-last.dwTime)&0xffffffff)/1000 if self.u.GetLastInputInfo(ctypes.byref(last)) else 0
        cursor=wt.POINT()
        if self.u.GetCursorPos(ctypes.byref(cursor)):
            obstacles.append(Rect(cursor.x-28,cursor.y-28,56,56))
        else:unknown[0]=True
        self.cached=Desktop(work,tuple(obstacles),idle,not unknown[0]);return self.cached
    def place(self,r):
        # Native coordinates also support negative-monitor origins, unlike
        # Tk geometry offsets interpreted as distance from screen right/bottom.
        return bool(self.u.SetWindowPos(self.hwnd(),None,r.x,r.y,r.w,r.h,
                                        0x0004|0x0010|0x0200))
