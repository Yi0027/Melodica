// Services,PlatformGraphics.swift
// Cross-platform image and color typealiases and helper extensions for macOS (AppKit) and iOS (UIKit).

import SwiftUI

#if os(macOS)
import AppKit

public typealias PlatformImage = NSImage
public typealias PlatformColor = NSColor

extension NSImage {
    public nonisolated var platformCGImage: CGImage? {
        cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    public nonisolated func jpegData(compressionQuality: CGFloat = 0.8) -> Data? {
        guard let tiffData = self.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData) else {
            return nil
        }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }

    public nonisolated func pngData() -> Data? {
        guard let tiffData = self.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData) else {
            return nil
        }
        return bitmap.representation(using: .png, properties: [:])
    }

    public nonisolated static func from(contentsOf url: URL) -> PlatformImage? {
        NSImage(contentsOf: url)
    }
}

#elseif os(iOS)
import UIKit

public typealias PlatformImage = UIImage
public typealias PlatformColor = UIColor

extension UIImage {
    public nonisolated var platformCGImage: CGImage? {
        cgImage
    }

    public nonisolated static func from(contentsOf url: URL) -> PlatformImage? {
        UIImage(contentsOfFile: url.path)
    }
}
#endif

extension Image {
    public init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #elseif os(iOS)
        self.init(uiImage: platformImage)
        #endif
    }
}
