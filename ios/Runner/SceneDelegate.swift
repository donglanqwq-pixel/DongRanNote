import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    for context in connectionOptions.urlContexts where context.url.isFileURL {
      NotesFilesBridge.receive(context.url)
    }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    let remaining = Set(URLContexts.filter { !$0.url.isFileURL })
    for context in URLContexts where context.url.isFileURL { NotesFilesBridge.receive(context.url) }
    if !remaining.isEmpty { super.scene(scene, openURLContexts: remaining) }
  }
}
