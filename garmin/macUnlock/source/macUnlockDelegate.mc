import Toybox.Lang;
import Toybox.WatchUi;

class macUnlockDelegate extends WatchUi.BehaviorDelegate {

    function initialize() {
        BehaviorDelegate.initialize();
    }

    function onMenu() as Boolean {
        WatchUi.pushView(new Rez.Menus.MainMenu(), new macUnlockMenuDelegate(), WatchUi.SLIDE_UP);
        return true;
    }

}