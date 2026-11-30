// Prints the apps that open .md and .yml files today. Reads only. check.sh compares the line before and after.
import AppKit
import UniformTypeIdentifiers

func defaultApp(_ name: String, _ type: String) -> String {
    let probe = FileManager.default.temporaryDirectory.appendingPathComponent("plain-default-probe.\(name)")
    try? Data().write(to: probe)
    defer { try? FileManager.default.removeItem(at: probe) }
    let byFile = NSWorkspace.shared.urlForApplication(toOpen: probe)?.path ?? "none"
    let byType = UTType(type).flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0)?.path } ?? "none"
    return "\(byFile) (by type: \(byType))"
}

print("DEFAULT APP for .md: \(defaultApp("md", "net.daringfireball.markdown")), for .yml: \(defaultApp("yml", "public.yaml"))")
