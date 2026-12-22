import AppKit
import OpenGL.GL
import VLCKit

// Prova del video VLC sul Mac senza il resto di Sala: `provavlc normale|sala film.mp4`.
// "normale" è una vista qualunque, "sala" la stessa catena di viste del player.

func say(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

@MainActor func tree(_ view: NSView, _ depth: Int = 0) {
    say(String(repeating: "  ", count: depth) + "\(type(of: view)) \(view.frame) alfa \(view.alphaValue) nascosta \(view.isHidden) livello \(view.layer.map { "\(type(of: $0)) \($0.frame) opacità \($0.opacity)" } ?? "no")")
    for child in view.subviews { tree(child, depth + 1) }
}

@MainActor func start() -> VLCMediaPlayer {
    let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
    window.title = CommandLine.arguments[1]
    let formats: [[NSOpenGLPixelFormatAttribute]] = [
        [UInt32(NSOpenGLPFADoubleBuffer), UInt32(NSOpenGLPFAAccelerated), UInt32(NSOpenGLPFANoRecovery), UInt32(NSOpenGLPFAColorSize), 24, UInt32(NSOpenGLPFAAlphaSize), 8, UInt32(NSOpenGLPFADepthSize), 24, 0],
        [UInt32(NSOpenGLPFADoubleBuffer), 0],
    ]
    for attributes in formats {
        guard let format = NSOpenGLPixelFormat(attributes: attributes), let gl = NSOpenGLContext(format: format, share: nil) else { say("OpenGL: formato rifiutato \(attributes.count)"); continue }
        gl.makeCurrentContext()
        say("OpenGL: " + String(cString: glGetString(GLenum(GL_RENDERER))) + " / " + String(cString: glGetString(GLenum(GL_VERSION))))
        NSOpenGLContext.clearCurrentContext()
    }

    let content = window.contentView!
    let player = VLCMediaPlayer()
    if CommandLine.arguments[1] == "sala" {
        let surface = UIView()
        surface.backgroundColor = .black
        surface.isUserInteractionEnabled = false
        surface.alpha = 0
        let canvas = UIView(frame: surface.bounds)
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.addSubview(canvas)
        player.drawable = canvas
        surface.frame = content.bounds
        content.addSubview(surface)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { UIView.animate(withDuration: 0.4) { surface.alpha = 1 } }
    } else {
        let view = NSView(frame: content.bounds)
        content.addSubview(view)
        player.drawable = view
    }
    VLCLibrary.shared().loggers = [VLCConsoleLogger()]
    player.media = VLCMedia(url: URL(filePath: CommandLine.arguments[2]))
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    player.play()
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
        say("tempo \(player.time.intValue) video \(player.videoSize) uscita \(player.hasVideoOut)")
        tree(content.superview!)
        player.saveVideoSnapshot(at: "/tmp/fotogramma-\(CommandLine.arguments[1]).png", withWidth: 0, andHeight: 0)
    }
    return player
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let player = MainActor.assumeIsolated { start() }
app.run()
