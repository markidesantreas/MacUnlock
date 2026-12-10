import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

class macUnlockApp extends Application.AppBase {
    private var _session as Session?;

    function initialize() {
        AppBase.initialize();
    }

    function onStart(state as Dictionary?) as Void {
        _session = new Session();
        // Opening the app is the request: unlock straight away (pair first if this watch isn't paired yet).
        _session.start(Session.MODE_UNLOCK);
    }

    function onStop(state as Dictionary?) as Void {
        if (_session != null) { _session.stop(); }
    }

    function getInitialView() as [Views] or [Views, InputDelegates] {
        var s = _session as Session;
        return [ new MainView(s), new MainDelegate(s) ];
    }
}
