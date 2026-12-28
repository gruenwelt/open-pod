import CarPlay
import UIKit

@MainActor final class CarScene:NSObject,CPTemplateApplicationSceneDelegate {
    static private(set) var connected = false
    private var browser: CarBrowser?
    func templateApplicationScene(_ templateApplicationScene:CPTemplateApplicationScene,didConnect interfaceController:CPInterfaceController) {
        Self.connected = true
        PlaybackEvents.shared.add("CarPlay connected")
        let browser = CarBrowser(interface:interfaceController)
        self.browser = browser
        interfaceController.setRootTemplate(browser.root(),animated:false,completion:nil)
    }
    func templateApplicationScene(_ templateApplicationScene:CPTemplateApplicationScene,didDisconnectInterfaceController interfaceController:CPInterfaceController) {
        Self.connected = false
        PlaybackEvents.shared.add("CarPlay disconnected")
        browser?.disconnect()
        browser = nil
    }
}
