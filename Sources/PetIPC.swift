import Foundation
import Darwin

// Local single-request AF_UNIX transport. Host-supplied strings never select
// a socket, file or destination. Both peers check the kernel-reported uid.
enum PetIPC {
    #if VERIFY_IPC
    static var testRoot:String?
    #endif
    static let root:String = {
        #if VERIFY_IPC
        if let testRoot {return testRoot}
        #endif
        var buffer=[CChar](repeating:0,count:1024)
        let n=confstr(_CS_DARWIN_USER_TEMP_DIR,&buffer,buffer.count)
        guard n>1 && n<=buffer.count else{return ""}
        return String(cString:buffer)+"local.tide.dafeiyu.v1"
    }()
    static var path:String {root+"/pet.sock"}
    enum Issue:Error {case access, unavailable, timeout, disconnected, invalid, cancelled}
    static func directory(create:Bool) throws {
        guard !root.isEmpty else{throw Issue.access}
        if create && mkdir(root,0o700) != 0 && errno != EEXIST {throw Issue.access}
        var statbuf=stat()
        guard lstat(root,&statbuf)==0 else{throw Issue.unavailable}
        guard statbuf.st_mode & S_IFMT == S_IFDIR, statbuf.st_uid==geteuid(), statbuf.st_mode & 0o077 == 0 else{throw Issue.access}
    }
    static func socketExists() throws -> Bool {
        var info=stat()
        guard lstat(path,&info)==0 else{
            if errno==ENOENT {return false}
            throw Issue.access
        }
        guard info.st_uid==geteuid(),info.st_mode & S_IFMT==S_IFSOCK else{throw Issue.access}
        return true
    }
    static func checkPeer(_ fd:Int32) throws {
        var uid=uid_t.max,gid=gid_t.max
        guard getpeereid(fd,&uid,&gid)==0 && uid==geteuid() else{throw Issue.access}
    }
    static func configure(_ fd:Int32) throws {
        var one:Int32=1
        guard fcntl(fd,F_SETFD,FD_CLOEXEC)==0,fcntl(fd,F_SETFL,O_NONBLOCK)==0,
              setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,socklen_t(MemoryLayout.size(ofValue:one)))==0 else{throw Issue.access}
    }
    static func endpoint(_ fd:Int32,listen:Bool,until:Int) throws {
        var addr=sockaddr_un()
        let bytes=Array(path.utf8)+[UInt8(0)]
        guard bytes.count<=MemoryLayout.size(ofValue:addr.sun_path) else{throw Issue.access}
        addr.sun_family=sa_family_t(AF_UNIX)
        addr.sun_len=UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of:&addr.sun_path){$0.copyBytes(from:bytes)}
        let len=socklen_t(addr.sun_len)
        let rc=withUnsafePointer(to:&addr){p in
            p.withMemoryRebound(to:sockaddr.self,capacity:1){
                listen ? Darwin.bind(fd,$0,len) : Darwin.connect(fd,$0,len)
            }
        }
        if rc==0 {return}
        guard !listen && errno==EINPROGRESS else{throw Issue.unavailable}
        try waitFor(fd,Int16(POLLOUT),until)
        var error:Int32=0, size=socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd,SOL_SOCKET,SO_ERROR,&error,&size)==0,error==0 else{throw Issue.unavailable}
    }
    private static func waitFor(_ fd:Int32,_ event:Int16,_ until:Int,cancelled:(()->Bool)?=nil) throws {
        var p=pollfd(fd:fd,events:event,revents:0)
        while true {
            if cancelled?()==true {throw Issue.cancelled}
            let left=until-PetCommand.nowMS
            guard left>0 else{throw Issue.timeout}
            // Only a cancellable long read needs periodic local cancellation
            // checks. No further request is sent to the pet during this wait.
            let result=poll(&p,1,Int32(cancelled==nil ? left:min(left,100)))
            if result<0 && errno==EINTR {continue}
            if result==0 {continue}
            guard result>0 && p.revents & event != 0 else{throw Issue.disconnected}
            return
        }
    }
    static func write(_ item:PetJSON,to fd:Int32,until:Int) throws {
        var bytes=try JSONSerialization.data(withJSONObject:item)
        bytes.append(10)
        try bytes.withUnsafeBytes{raw in
            var pos=0
            while pos<raw.count {
                try waitFor(fd,Int16(POLLOUT),until)
                let n=Darwin.send(fd,raw.baseAddress!.advanced(by:pos),raw.count-pos,0)
                if n<0 && (errno==EINTR || errno==EAGAIN) {continue}
                guard n>0 else{throw Issue.disconnected}
                pos+=n
            }
        }
    }
    static func read(_ fd:Int32,limit:Int,until:Int,cancelled:(()->Bool)?=nil) throws ->PetJSON {
        var line=Data(), buf=[UInt8](repeating:0,count:4096)
        while line.count<limit {
            try waitFor(fd,Int16(POLLIN),until,cancelled:cancelled)
            let n=recv(fd,&buf,min(buf.count,limit-line.count),0)
            if n<0 && (errno==EINTR || errno==EAGAIN) {continue}
            guard n>0 else{throw Issue.disconnected}
            if let i=buf[..<n].firstIndex(of:10) {
                guard i==n-1 else{throw Issue.invalid}
                line.append(contentsOf:buf[..<i])
                guard let item=try? JSONSerialization.jsonObject(with:line) as? PetJSON else{throw Issue.invalid}
                return item
            }
            line.append(contentsOf:buf[..<n])
        }
        throw Issue.invalid
    }

    // Probe the same single-instance lock used by the desktop app, never
    // create it or launch an app on a missing/disabled endpoint.
    private static func petPresent()->Bool {
        #if VERIFY_IPC
        let directory=URL(fileURLWithPath:root,isDirectory:true)
        #else
        let directory=FileManager.default.temporaryDirectory
        #endif
        let path=directory.appendingPathComponent("local.tide.whalepiano.session.lock").path
        let fd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW)
        guard fd>=0 else{return false}
        defer {close(fd)}
        return flock(fd,LOCK_SH|LOCK_NB) != 0 && errno==EWOULDBLOCK
    }

    static func call(name:String,arguments:PetJSON,cancelled:(()->Bool)?=nil)->PetJSON {
        var id=UUID().uuidString
        func failed(_ code:String,_ msg:String)->PetJSON {PetCommand.Failure(id,code,msg).response()}
        do {
            let command=try PetCommand(name:name,arguments:arguments)
            id=command.id
            let cancel=command.name=="wait_for_status" ? cancelled:nil
            if cancel?()==true {throw Issue.cancelled}
            let setup=min(command.deadline,PetCommand.nowMS+PetCommand.lifetimeMS)
            try directory(create:false)
            guard try socketExists() else{throw Issue.unavailable}
            let fd=socket(AF_UNIX,SOCK_STREAM,0)
            guard fd>=0 else{throw Issue.access}
            defer {close(fd)}
            try configure(fd)
            try endpoint(fd,listen:false,until:setup)
            try checkPeer(fd)
            try write(command.wire,to:fd,until:setup)
            let reply=try read(fd,limit:65536,until:command.deadline,cancelled:cancel)
            guard reply["version"] as? Int==PetCommand.version,reply["command_id"] as? String==id,
                  reply["ok"] is Bool else{throw Issue.invalid}
            return reply
        } catch let failure as PetCommand.Failure {return failure.response()}
          catch Issue.unavailable {
            return petPresent() ? failed("control_disabled","请在当前桌宠的右键菜单开启本机 MCP 控制，或检查版本。")
                                : failed("pet_not_running","请先启动支持 MCP 的鲸鱼娘。")
          } catch Issue.access {return failed("access_denied","本地控制通道不可用或不属于当前用户。")}
          catch Issue.cancelled {return failed("cancelled","已取消状态等待。")}
          catch Issue.timeout {return failed("timeout","等待超时。请按原命令 ID 查询或重试。")}
          catch {return failed("disconnected","连接中断。请先按原命令 ID 查询结果。")}
    }
}
