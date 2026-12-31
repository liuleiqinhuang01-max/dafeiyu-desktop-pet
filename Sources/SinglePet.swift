import AppKit
import Darwin

/// All modern builds share a per-user advisory lock independent of their
/// installation directory. The OS releases it on normal exit or crash.
enum SinglePet {
    static let reveal=Notification.Name("local.tide.whalepiano.reveal")
    static let prior=["local.tide.whalepiano.acoustic","local.tide.whalepiano.skins","local.tide.whalepiano.duet","local.tide.whalepiano"]
    private static var descriptor:Int32 = -1
    static func claim(_ at:URL=FileManager.default.temporaryDirectory.appendingPathComponent("local.tide.whalepiano.session.lock")) -> Bool {
        let fd=open(at.path,O_CREAT|O_RDWR|O_CLOEXEC|O_NOFOLLOW,0o600)
        guard fd>=0 else{return false}
        guard flock(fd,LOCK_EX|LOCK_NB)==0 else{close(fd);return false}
        descriptor=fd
        return true
    }
    static func legacy() -> [NSRunningApplication] {
        prior.flatMap { id in
            NSRunningApplication.runningApplications(withBundleIdentifier:id).filter {
                $0.processIdentifier != getpid() && !$0.isTerminated &&
                $0.executableURL?.lastPathComponent=="WhalePiano" && $0.bundleIdentifier==id
            }
        }
    }
    /// Do not open a window or a second tap until previous releases have
    /// relinquished their window and sound. Only request normal termination.
    static func replaceLegacy(_ ready:@escaping (Int)->Void) {
        let previous=legacy()
        for old in previous {old.terminate()}
        func check(_ tries:Int) {
            guard legacy().isEmpty else {
                if tries>0 {
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.1){check(tries-1)}
                } else {
                    NSApp.terminate(nil)
                }
                return
            }
            ready(previous.count)
        }
        check(45)
    }
}
