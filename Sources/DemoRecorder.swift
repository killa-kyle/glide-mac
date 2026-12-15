import AppKit
import ScreenCaptureKit
import AVFoundation

// Explicit, short, video-only recording. Window IDs are pinned before the run.
@MainActor final class DemoRecorder {
    let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let pool: AVAssetWriterInputPixelBufferAdaptor
    private let sources: [(SCContentFilter,SCStreamConfiguration)]
    private var capture: Task<Void,Never>?
    private var frames = 0
    private var started = 0.0
    static func create(app:NSRunningApplication) async throws -> DemoRecorder {
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
        let scope = try DesktopWindow(app)
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let position = scope.attr(scope.window,kAXPositionAttribute),
              let dimensions = scope.attr(scope.window,kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue,.cgPoint,&point),
              AXValueGetValue(dimensions as! AXValue,.cgSize,&size) else {throw Problem("Window geometry unavailable")}
        let pair = try [app.processIdentifier].map { pid -> SCWindow in
            let windows = content.windows.filter { w in
                return w.owningApplication?.processID == pid && w.windowLayer == 0 && abs(w.frame.minX-point.x)<3 && abs(w.frame.minY-point.y)<3
                  && abs(w.frame.width-size.width)<3 && abs(w.frame.height-size.height)<3
            }
            guard windows.count == 1, let window = windows.first else {
                let name = pid == getpid() ? "Glide" : "target"
                throw Problem("Expected one visible "+name+" window, found "+String(windows.count))
            }
            return window
        }
        return try DemoRecorder(pair)
    }
    private init(_ windows:[SCWindow]) throws {
        url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Glide-\(UUID().uuidString.prefix(8)).mp4")
        sources = windows.map { window in
            let f = SCContentFilter(desktopIndependentWindow:window)
            let c = SCStreamConfiguration()
            c.ignoreShadowsSingleWindow = true
            c.showsCursor = false
            let scale = min(2,1400/window.frame.width)
            c.width = Int(window.frame.width*scale)
            c.height = Int(window.frame.height*scale)
            return (f,c)
        }
        writer = try AVAssetWriter(outputURL:url,fileType:.mp4)
        input = AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:1920,AVVideoHeightKey:1080,AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:6500000]])
        input.expectsMediaDataInRealTime = true
        pool = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,kCVPixelBufferWidthKey as String:1920,kCVPixelBufferHeightKey as String:1080])
        guard writer.canAdd(input) else { throw Problem("Cannot create video input") }
        writer.add(input)
        guard writer.startWriting() else {throw Problem("Cannot record to Movies")}
        writer.startSession(atSourceTime:.zero)
    }
    func start() {
        started = CACurrentMediaTime()
        capture = Task {
            while !Task.isCancelled && CACurrentMediaTime()-started < 30 {
                do {
                    guard let view = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })?.contentView,
                          let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { break }
                    view.cacheDisplay(in:view.bounds,to:bitmap)
                    guard let left = bitmap.cgImage else { break }
                    let right = try await SCScreenshotManager.captureImage(contentFilter:sources[0].0,configuration:sources[0].1)
                    try Task.checkCancellation()
                    draw([left,right])
                    try await Task.sleep(for:.milliseconds(55))
                } catch { break }
            }
        }
    }
    private func draw(_ images:[CGImage]) {
        guard input.isReadyForMoreMediaData,let buffers = pool.pixelBufferPool else {return}
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil,buffers,&buffer)
        guard let b = buffer else {return}
        CVPixelBufferLockBaseAddress(b,[])
        do {
            defer { CVPixelBufferUnlockBaseAddress(b,[]) }
            guard let ctx = CGContext(data:CVPixelBufferGetBaseAddress(b),width:1920,height:1080,bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(b),space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue|CGImageAlphaInfo.premultipliedFirst.rawValue) else {return}
            ctx.setFillColor(CGColor(red:0.036,green:0.039,blue:0.042,alpha:1))
            ctx.fill(CGRect(x:0,y:0,width:1920,height:1080))
            ctx.interpolationQuality = .high
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext:ctx,flipped:false)
            defer {NSGraphicsContext.restoreGraphicsState()}
            NSApp.applicationIconImage.draw(in:CGRect(x:44,y:944,width:94,height:94))
            func text(_ str:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ color:NSColor) {
                (str as NSString).draw(at:CGPoint(x:x,y:y),withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:.semibold),.foregroundColor:color])
            }
            text("Glide",150,962,46,.white)
            text("  /   DESKTOP RUN",302,973,24,.lightGray)
            text(String(format:"●  REC    %05.2f s",CACurrentMediaTime()-started),1570,970,27,.systemMint)
            text("01     CONTROLS",52,872,20,.lightGray)
            text("02     APPLICATION",832,872,20,.lightGray)
            ctx.setFillColor(CGColor(gray:0.3,alpha:1))
            ctx.fill(CGRect(x:52,y:920,width:1816,height:1))
            for (i,image) in images.enumerated() {
                let region = i==0 ? CGRect(x:52,y:58,width:744,height:780) : CGRect(x:832,y:58,width:1036,height:780)
                let ratio = min(region.width/CGFloat(image.width),region.height/CGFloat(image.height))
                let w = CGFloat(image.width)*ratio,h = CGFloat(image.height)*ratio
                ctx.draw(image,in:CGRect(x:region.midX-w/2,y:region.maxY-h,width:w,height:h))
            }
        }
        let stamp = CMTime(seconds:frames==0 ? 0 : CACurrentMediaTime()-started,preferredTimescale:600)
        if pool.append(b,withPresentationTime:stamp) {frames += 1}
    }
    func finish() async -> String {
        capture?.cancel()
        await capture?.value
        input.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed && frames > 1 ? "Movies/"+url.lastPathComponent : "Recording incomplete"
    }
}
