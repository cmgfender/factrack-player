import SwiftUI
import CoreImage.CIFilterBuiltins
import Factrack

/// A note's proof: the source, the exact passage, and a QR code to open the link on a phone.
struct ProofView: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack {
                Text(note.text).font(.title3.bold())
                Spacer()
                NoteBadges(note: note)
            }
            ForEach(Array(note.sources.enumerated()), id: \.offset) { _, src in
                HStack(alignment: .top, spacing: 40) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(src.name).font(.headline)
                        Text("“\(src.quote)”").font(.body.italic())
                        Text(src.url).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                        if let r = src.retrieved {
                            Text("Checked \(r)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    QRCodeView(text: src.url, size: 220)
                }
            }
        }
        .padding(60)
        .frame(maxWidth: 1400)
    }
}

struct NoteBadges: View {
    let note: Note

    var body: some View {
        HStack(spacing: 10) {
            if let c = note.category {
                Text(c.capitalized).font(.caption2).padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.white.opacity(0.15), in: Capsule())
            }
            if !note.reviewed {
                Text("Unreviewed").font(.caption2).padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.orange.opacity(0.35), in: Capsule())
            }
            if note.origin == "ai" {
                Text("AI-written").font(.caption2).padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.white.opacity(0.15), in: Capsule())
            }
        }
    }
}

struct QRCodeView: View {
    let text: String
    var size: CGFloat = 240

    var body: some View {
        if let img = Self.make(text) {
            Image(uiImage: img)
                .interpolation(.none)
                .resizable()
                .frame(width: size, height: size)
                .padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    static func make(_ text: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
