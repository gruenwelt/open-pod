import CarPlay
import UIKit

@MainActor final class CarScene:NSObject,CPTemplateApplicationSceneDelegate {
    static private(set) var connected = false
    private var interface:CPInterfaceController?
    func templateApplicationScene(_ templateApplicationScene:CPTemplateApplicationScene,didConnect interfaceController:CPInterfaceController) {
        Self.connected = true
        PlaybackEvents.shared.add("CarPlay connected")
        interface = interfaceController
        let rows:[(PodAction,String,String)] = [
            (.toggle,"Play or pause","playpause.fill"),
            (.shuffle,"Shuffle library","shuffle"),
            (.favorites,"Play favorites","heart.fill"),
            (.downloads,"Play downloads","arrow.down.circle.fill")
        ]
        let items = rows.map { action,title,icon in
            let row = CPListItem(text:title,detailText:nil,image:UIImage(systemName:icon))
            row.handler = { [weak self] _,done in
                Task { @MainActor in
                    defer { done() }
                    guard let self,let interface = self.interface else { return }
                    do {
                        try await Player.shared.runAction(action)
                        guard self.interface === interface else { return }
                        interface.pushTemplate(CPNowPlayingTemplate.shared,animated:true,completion:nil)
                    } catch {
                        guard self.interface === interface else { return }
                        let close = CPAlertAction(title:"OK",style:.default) { [weak interface] _ in
                            interface?.dismissTemplate(animated:true,completion:nil)
                        }
                        let alert = CPAlertTemplate(titleVariants:["Playback unavailable"],actions:[close])
                        interface.presentTemplate(alert,animated:true,completion:nil)
                    }
                }
            }
            return row
        }
        let list = CPListTemplate(title:"Open Pod",sections:[CPListSection(items:items)])
        interfaceController.setRootTemplate(list,animated:false,completion:nil)
    }
    func templateApplicationScene(_ templateApplicationScene:CPTemplateApplicationScene,didDisconnectInterfaceController interfaceController:CPInterfaceController) {
        Self.connected = false
        PlaybackEvents.shared.add("CarPlay disconnected")
        interface = nil
    }
}
