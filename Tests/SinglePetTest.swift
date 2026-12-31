import Foundation
@main enum SinglePetTest {
    static func main() {
        let path=URL(fileURLWithPath:CommandLine.arguments[1])
        let won=SinglePet.claim(path)
        if won {print("owner");Thread.sleep(forTimeInterval:0.8)} else {print("already running")}
    }
}
