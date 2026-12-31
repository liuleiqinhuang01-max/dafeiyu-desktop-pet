import Foundation
import Darwin

// Run only in a temporary namespace, with no desktop app or sound device.
@main enum TransportTest {
    static func check(_ pass:Bool,_ line:Int=#line) {
        if !pass {print("FAIL Transport.swift",line);fflush(stdout);exit(1)}
    }
    static func error(_ data:PetJSON)->String? {(data["error"] as? PetJSON)?["code"] as? String}
    static func client()->Int32 {
        let fd=socket(AF_UNIX,SOCK_STREAM,0)
        try! PetIPC.configure(fd)
        try! PetIPC.endpoint(fd,listen:false,until:PetCommand.nowMS+500)
        try! PetIPC.checkPeer(fd)
        return fd
    }
    static func send(_ json:PetJSON)->PetJSON {
        let fd=client()
        defer {close(fd)}
        let end=PetCommand.nowMS+1000
        try! PetIPC.write(json,to:fd,until:end)
        return try! PetIPC.read(fd,limit:8192,until:end)
    }
    // Test state and the wait registry are observed only on the main queue.
    final class Fixture {
        var writes=0, reads=0, token="A"
        func apply(_ command:PetCommand)->PetJSON {
            if !command.readOnly {writes+=1}
            var reply=PetCommand.reply(command.id,phase:"completed",state:["writes":writes,"status_token":token])
            if command.name=="wait_for_status" {
                reads+=1
                reply["changed"]=command.value != token
            }
            return reply
        }
    }
    static func waitFD(_ token:String)->Int32 {
        let command=try! PetCommand(name:"wait_for_status",arguments:["after":token])
        check(command.readOnly && command.waitMS==10000)
        let fd=client()
        try! PetIPC.write(command.wire,to:fd,until:PetCommand.nowMS+1000)
        return fd
    }
    static func take(_ fd:Int32)->PetJSON {
        defer {close(fd)}
        return try! PetIPC.read(fd,limit:8192,until:PetCommand.nowMS+1500)
    }
    static func expectPending(_ listener:PetListener,_ count:Int) {
        let end=PetCommand.nowMS+1200
        while DispatchQueue.main.sync(execute:{listener.pendingWaits}) != count {
            check(PetCommand.nowMS<end)
            usleep(2000)
        }
    }
    static func exerciseWaits(_ listener:PetListener,_ fixture:Fixture) {
        let command="wait_for_status"
        for invalid:Any in [49,15001,true,51.5,"0",NSNull()] {
            check(error(PetIPC.call(name:command,arguments:["after":"A","timeout_ms":invalid]))=="invalid_arguments")
        }
        check(error(PetIPC.call(name:command,arguments:[:]))=="invalid_arguments")
        let soon=try! PetCommand(name:command,arguments:["after":"A","timeout_ms":50])
        var stale=soon.wire
        stale["deadline_ms"]=PetCommand.nowMS+PetCommand.lifetimeMS+15000
        check(error(send(stale))=="invalid_request")
        stale["deadline_ms"]=PetCommand.nowMS-1
        check(error(send(stale))=="timeout")
        let immediate=PetIPC.call(name:command,arguments:["after":"old"])
        check(immediate["changed"] as? Bool==true)
        let baseline=DispatchQueue.main.sync {fixture.reads}
        let start=PetCommand.nowMS
        let timeout=PetIPC.call(name:command,arguments:["after":"A","timeout_ms":120])
        check(timeout["changed"] as? Bool==false && timeout["ok"] as? Bool==true)
        check((110..<1300).contains(PetCommand.nowMS-start))
        // One snapshot on registration and one at expiration, never polling.
        check(DispatchQueue.main.sync {fixture.reads}==baseline+2)
        let cancelStart=PetCommand.nowMS
        let cancelled=PetIPC.call(name:command,arguments:["after":"A","timeout_ms":15000],
                                  cancelled:{PetCommand.nowMS-cancelStart>=50})
        check(error(cancelled)=="cancelled" && PetCommand.nowMS-cancelStart<1000)
        expectPending(listener,0)
        print("PASS status cursor, bounded deadline, unchanged timeout without polling, local cancellation")

        var fds=[Int32]()
        for i in 1...PetListener.waitLimit {
            fds.append(waitFD("A"))
            expectPending(listener,i)
        }
        check(error(PetIPC.call(name:command,arguments:["after":"A"]))=="busy")
        let healthy=PetIPC.call(name:"get_status",arguments:[:])
        check(healthy["ok"] as? Bool==true)
        close(fds.removeLast())
        expectPending(listener,PetListener.waitLimit-1)
        fds.append(waitFD("A"))
        expectPending(listener,PetListener.waitLimit)
        DispatchQueue.main.sync {listener.signalChange()}
        expectPending(listener,PetListener.waitLimit)
        DispatchQueue.main.sync {fixture.token="B";listener.signalChange()}
        for fd in fds {
            let reply=take(fd)
            check(reply["changed"] as? Bool==true)
            check((reply["state"] as? PetJSON)?["status_token"] as? String=="B")
        }
        expectPending(listener,0)
        // Race the signal against registration. Either order must yield B -> C.
        let racing=waitFD("B")
        DispatchQueue.main.sync {fixture.token="C";listener.signalChange()}
        check(take(racing)["changed"] as? Bool==true)
        print("PASS \(fds.count) concurrent waits, busy limit, free ordinary channel, EOF cleanup, broadcast and registration race")
        let stopped=waitFD("C")
        expectPending(listener,1)
        DispatchQueue.main.sync {listener.stop()}
        check(error(take(stopped))=="control_disabled")
        expectPending(listener,0)
        print("PASS disabling control releases parked reads")
    }
    static func main() {
        let base=FileManager.default.temporaryDirectory.appendingPathComponent("dfy-test-"+UUID().uuidString.prefix(10))
        PetIPC.testRoot=base.path
        let get={PetIPC.call(name:"get_status",arguments:[:])}
        check(error(get())=="pet_not_running")
        print("PASS absent endpoint, no app created")
        let fixture=Fixture()
        let listener=try! PetListener(handler:fixture.apply)
        var info=stat()
        check(lstat(PetIPC.root,&info)==0 && info.st_mode & 0o777 == 0o700)
        check(lstat(PetIPC.path,&info)==0 && info.st_mode & 0o777 == 0o600)
        let duplicate=try? PetListener{_ in [:]}
        check(duplicate==nil)
        print("PASS process lock, 0700 directory, 0600 socket")
        DispatchQueue.global().async {
            let healthy=get()
            check(healthy["ok"] as? Bool==true)
            let initial=try! PetCommand(name:"set_expression",arguments:["expression":"neutral"])
            var wire=initial.wire
            wire["deadline_ms"]=PetCommand.nowMS-1
            check(error(send(wire))=="timeout")
            wire=initial.wire
            wire["version"]=2
            check(error(send(wire))=="unsupported_version")
            wire["version"]=true
            check(error(send(wire))=="unsupported_version")
            wire=initial.wire
            wire["name"]="missing"
            check(error(send(wire))=="unknown_tool")
            wire=initial.wire
            wire["arguments"]=["command_id":"bad","expression":"neutral","extra":true]
            check(error(send(wire))=="invalid_arguments")
            for invalid:Any in [1,0,"true",NSNull(),["value":true]] {
                let r=PetIPC.call(name:"set_piano_enabled",arguments:["enabled":invalid])
                check(error(r)=="invalid_arguments")
            }
            for invalid in ["",String(repeating:"a",count:65),"a\n","a b"] {
                check(error(PetIPC.call(name:"get_status",arguments:["command_id":invalid]))=="invalid_arguments")
            }
            print("PASS rejected stale, wrong version, unknown name, invalid flags and IDs on both boundaries")
            let broken=client()
            _="{".withCString {Darwin.send(broken,$0,1,0)}
            close(broken)
            let slow=client()
            let longWait=waitFD("A")
            expectPending(listener,1)
            let start=PetCommand.nowMS
            check(get()["ok"] as? Bool==true && PetCommand.nowMS-start<1000)
            usleep(2700000)
            var tmp:UInt8=0
            check(recv(slow,&tmp,1,0)==0)
            close(slow)
            expectPending(listener,1)
            check(DispatchQueue.main.sync {fixture.reads}==1)
            close(longWait)
            expectPending(listener,0)
            let fresh=get()
            check((fresh["state"] as? PetJSON)?["writes"] as? Int==0)
            print("PASS partial disconnect, independent healthy client, slow peer timeout and zero unintended commands")
            let notes:[PetJSON]=(0..<4096).map {
                ["at":$0*36,"ticks":28,"midi":$0%2==0 ? 50:70,"hand":$0%2==0 ? "left":"right","velocity":81]
            }
            let score:PetJSON=["version":3,"ppq":480,"length_ticks":4096*36,"bpm":100,
                               "source_sha256":String(repeating:"b",count:64),"notes":notes]
            let large=PetIPC.call(name:"import_score",arguments:["score":score])
            check((large["state"] as? PetJSON)?["writes"] as? Int==1)
            print("PASS maximum 4096-note stereo-hand score over bounded IPC")
            exerciseWaits(listener,fixture)
            check((try? PetIPC.socketExists())==false)
            let lock=open(base.appendingPathComponent("local.tide.whalepiano.session.lock").path,O_CREAT|O_RDWR,0o600)
            check(lock>=0 && flock(lock,LOCK_EX|LOCK_NB)==0)
            check(error(get())=="control_disabled")
            close(lock)
            check(error(get())=="pet_not_running")
            try? FileManager.default.removeItem(at:base)
            print("PASS disable removed endpoint, live lock distinguishes control_disabled from pet_not_running")
            exit(0)
        }
        dispatchMain()
    }
}
