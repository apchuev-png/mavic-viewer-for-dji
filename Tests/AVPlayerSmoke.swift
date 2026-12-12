import Foundation
import AVFoundation
let player = AVPlayer(url: URL(string:CommandLine.arguments[1])!)
player.isMuted = true
player.automaticallyWaitsToMinimizeStalling = false
player.play()
let output=AVPlayerItemVideoOutput(pixelBufferAttributes:nil)
player.currentItem?.add(output)
let end=Date().addingTimeInterval(25)
while Date()<end {
 RunLoop.current.run(until:Date().addingTimeInterval(0.2))
 if output.hasNewPixelBuffer(forItemTime:player.currentTime()) { print("PASS native AVPlayer HLS playback"); exit(0) }
 if player.currentItem?.status == .failed { print(player.currentItem?.error as Any); exit(1) }
}
for e in player.currentItem?.errorLog()?.events ?? [] { print(e.errorStatusCode,e.errorDomain,e.errorComment as Any) }
print("Playback timed out",player.currentTime().seconds, player.currentItem?.status.rawValue as Any, player.timeControlStatus.rawValue, player.reasonForWaitingToPlay as Any, player.currentItem?.error as Any, player.currentItem?.errorLog()?.events as Any);exit(1)
