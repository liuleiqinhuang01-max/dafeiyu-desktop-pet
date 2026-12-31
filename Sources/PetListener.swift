import Foundation
import Darwin

/// The endpoint exists only while the desktop app permits control. Socket
/// reads and writes run off the main and audio threads. Applying a command
/// and capturing its resulting state are a single main-thread operation.
final class PetListener {
    typealias Handler=(PetCommand)->PetJSON
    private let source:DispatchSourceRead
    private let directory:Int32
    private var handler:Handler?
    private let capacity=DispatchSemaphore(value:8)
    private let workers=DispatchQueue(label:"local.tide.pet.requests",attributes:.concurrent)
    // Parked reads reserve neither ordinary request slots nor worker threads.
    // The main queue owns this dictionary and all changes to a wait's lifetime.
    private final class Wait {
        let command:PetCommand, fd:Int32, peer:DispatchSourceRead
        let timer=DispatchSource.makeTimerSource(queue:.main)
        init(_ command:PetCommand,_ fd:Int32) {
            self.command=command
            self.fd=fd
            peer=DispatchSource.makeReadSource(fileDescriptor:fd,queue:.main)
        }
    }
    private var waiting=[Int32:Wait]()
    #if VERIFY_IPC
    var pendingWaits:Int {waiting.count}
    #endif
    static let waitLimit=16
    private let waitCapacity=DispatchSemaphore(value:PetListener.waitLimit)

    init(handler:@escaping Handler) throws {
        try PetIPC.directory(create:true)
        let directory=open(PetIPC.root,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard directory>=0 else{throw PetIPC.Issue.access}
        let fd=socket(AF_UNIX,SOCK_STREAM,0)
        var bound=false
        do {
            guard fd>=0,flock(directory,LOCK_EX|LOCK_NB)==0 else{throw PetIPC.Issue.unavailable}
            try PetIPC.configure(fd)
            if try PetIPC.socketExists(),unlink(PetIPC.path) != 0 {throw PetIPC.Issue.access}
            try PetIPC.endpoint(fd,listen:true,until:0)
            bound=true
            guard chmod(PetIPC.path,0o600)==0,listen(fd,8)==0 else{throw PetIPC.Issue.access}
        } catch {
            if bound {unlink(PetIPC.path)}
            if fd>=0 {close(fd)}
            close(directory)
            throw error
        }
        self.directory=directory
        self.handler=handler
        let queue=DispatchQueue(label:"local.tide.pet.accept")
        source=DispatchSource.makeReadSource(fileDescriptor:fd,queue:queue)
        source.setCancelHandler {close(fd)}
        source.setEventHandler { [weak self] in self?.acceptPending(fd) }
        source.resume()
    }

    // Only the desktop owner calls stop, on the same queue as the handler.
    func stop() {
        guard handler != nil else{return}
        handler=nil
        for wait in waiting.values {
            finish(wait,PetCommand.Failure(wait.command.id,"control_disabled","控制已关闭").response())
        }
        source.cancel()
        unlink(PetIPC.path)
        close(directory)
    }
    deinit {stop()}

    /// Call on the main queue after updating the public status token.
    func signalChange() {
        for wait in waiting.values { refresh(wait) }
    }

    private func refresh(_ wait:Wait,timedOut:Bool=false) {
        guard waiting[wait.fd] === wait, let handler else{return}
        let reply=handler(wait.command)
        if timedOut || reply["ok"] as? Bool != true || reply["changed"] as? Bool != false {
            finish(wait,reply)
        }
    }

    private func finish(_ wait:Wait,_ reply:PetJSON?) {
        let fd=wait.fd, deadline=wait.command.deadline
        guard waiting[fd] === wait else{return}
        waiting[fd]=nil
        wait.timer.cancel()
        // Don't write or close until the dispatch source has released the
        // descriptor. Keep the separate slot through the final bounded write.
        wait.peer.setCancelHandler { [workers,waitCapacity] in
            workers.async {
                defer {close(fd);waitCapacity.signal()}
                if let reply {
                    try? PetIPC.write(reply,to:fd,until:min(deadline,PetCommand.nowMS+PetCommand.lifetimeMS))
                }
            }
        }
        wait.peer.cancel()
    }

    private func park(_ command:PetCommand,_ fd:Int32) {
        let wait=Wait(command,fd)
        waiting[fd]=wait
        // Only one request per connection. EOF or extra bytes revoke the wait.
        wait.peer.setEventHandler { [weak self,weak wait] in
            if let wait {self?.finish(wait,nil)}
        }
        wait.timer.setEventHandler { [weak self,weak wait] in
            if let wait {self?.refresh(wait,timedOut:true)}
        }
        let delay=max(0,min(command.waitMS,command.deadline-PetCommand.nowMS-100))
        wait.timer.schedule(deadline:.now() + .milliseconds(delay),leeway:.milliseconds(1))
        wait.peer.activate()
        wait.timer.activate()
    }

    private func acceptPending(_ fd:Int32) {
        for _ in 0..<16 {
            let client=accept(fd,nil,nil)
            if client<0 {return}
            guard capacity.wait(timeout:.now()) == .success else{close(client);continue}
            let until=PetCommand.nowMS+PetCommand.lifetimeMS
            workers.async { [weak self,capacity] in
                var parked=false
                defer {if !parked {close(client)};capacity.signal()}
                do {
                    try PetIPC.configure(client)
                    try PetIPC.checkPeer(client)
                    let json=try PetIPC.read(client,limit:PetCommand.requestLimit,until:until)
                    let command=try PetCommand(wire:json)
                    let result=DispatchQueue.main.sync { ()->PetJSON in
                        guard let self, let execute=self.handler else{
                            return PetCommand.Failure(command.id,"control_disabled","本机控制已关闭").response()
                        }
                        guard PetCommand.nowMS<min(command.deadline,until) else{
                            return PetCommand.Failure(command.id,"timeout","过期命令已丢弃").response()
                        }
                        let reply=execute(command)
                        if command.name=="wait_for_status", reply["ok"] as? Bool==true,
                           reply["changed"] as? Bool==false {
                            guard self.waitCapacity.wait(timeout:.now()) == .success else {
                                return PetCommand.Failure(command.id,"busy","状态等待已满，请稍后重试").response()
                            }
                            // Checking the token and registering on the same
                            // queue turn prevents a change from slipping between.
                            self.park(command,client)
                            parked=true
                        }
                        return reply
                    }
                    if !parked {try PetIPC.write(result,to:client,until:until)}
                } catch let failure as PetCommand.Failure {
                    try? PetIPC.write(failure.response(),to:client,until:until)
                } catch {return}
            }
        }
    }
}
