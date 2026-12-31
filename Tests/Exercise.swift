import Foundation
// Scale and semitone exercises only. Share one clock for the offline sound
// engine and the visual test so struck notes stay aligned.
enum Exercise {
    static let notes=[48,50,52,53,55,57,59,60,59,57,55,53,52,50,48,0,60,62,64,65,67,69,71,72,71,69,67,65,64,62,60,0,60,61,62,63,64,65,66,67,68,69,70,71,72,0,0,0]
    static let count=notes.count*10
    static func midi(_ frame:Int)->Int? {
        let n=notes[(frame/10)%notes.count]
        return n==0 ? nil:n
    }
    static func sing(_ i:Int)->Double { (160..<310).contains(i) ? min(0.98,Double(i-160)/6.0):0 }
}
