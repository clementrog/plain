import UIKit
import Combine

/// Hold the grant until the bytes/bookmark have been retained, even while an unsaved decision waits.
@MainActor
final class IncomingFile {
    let url:URL
    let inPlace:Bool
    private let accessed:Bool
    init(url:URL,inPlace:Bool) {
        self.url=url;self.inPlace=inPlace
        accessed=url.startAccessingSecurityScopedResource()
    }
    func finished() { if accessed { url.stopAccessingSecurityScopedResource() } }
}
@MainActor
final class IncomingFiles: ObservableObject {
    static let shared=IncomingFiles()
    @Published var request:IncomingFile?
    weak var connectedScene:UIWindowScene?
    func receive(_ url:URL,inPlace:Bool) {
        let incoming=IncomingFile(url:url,inPlace:inPlace)
        if url.isFileURL,url.pathExtension.lowercased() != "plaintheme" { request=incoming } else { AddTheme.receive(incoming) }
    }
}
@MainActor
final class PlainAppDelegate:NSObject,UIApplicationDelegate {
    func application(_ application:UIApplication,configurationForConnecting session:UISceneSession,options:UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration=UISceneConfiguration(name:nil,sessionRole:session.role)
        configuration.delegateClass=PlainSceneDelegate.self
        return configuration
    }
    func application(_ application:UIApplication,open url:URL,options:[UIApplication.OpenURLOptionsKey:Any]=[:]) -> Bool {
        IncomingFiles.shared.receive(url,inPlace:options[.openInPlace] as? Bool ?? false);return true
    }
}
@MainActor
final class PlainSceneDelegate:NSObject,UIWindowSceneDelegate {
    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options:UIScene.ConnectionOptions) { IncomingFiles.shared.connectedScene=scene as? UIWindowScene;receive(options.urlContexts) }
    func scene(_ scene:UIScene,openURLContexts contexts:Set<UIOpenURLContext>) { receive(contexts) }
    private func receive(_ contexts:Set<UIOpenURLContext>) {
        for context in contexts { IncomingFiles.shared.receive(context.url,inPlace:context.options.openInPlace) }
    }
}
