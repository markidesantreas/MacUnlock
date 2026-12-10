import Toybox.Lang;
import Toybox.WatchUi;

class MainDelegate extends WatchUi.BehaviorDelegate {
    private var _session as Session;

    function initialize(session as Session) {
        BehaviorDelegate.initialize();
        _session = session;
    }

    function onSelect() as Boolean {
        _session.start(Session.MODE_UNLOCK);
        return true;
    }

    function onMenu() as Boolean {
        var menu = new WatchUi.Menu2({:title => "MacUnlock"});
        menu.addItem(new WatchUi.MenuItem("Unlock Mac", null, :unlock, null));
        menu.addItem(new WatchUi.MenuItem("Lock Mac", null, :lock, null));
        menu.addItem(new WatchUi.MenuItem("Pair with Mac", null, :pair, null));
        if (Session.isPaired()) { menu.addItem(new WatchUi.MenuItem("Forget pairing", null, :forget, null)); }
        WatchUi.pushView(menu, new MainMenuDelegate(_session), WatchUi.SLIDE_UP);
        return true;
    }
}

class MainMenuDelegate extends WatchUi.Menu2InputDelegate {
    private var _session as Session;

    function initialize(session as Session) {
        Menu2InputDelegate.initialize();
        _session = session;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        WatchUi.popView(WatchUi.SLIDE_DOWN);
        if (id == :unlock) { _session.start(Session.MODE_UNLOCK); }
        else if (id == :lock) { _session.start(Session.MODE_LOCK); }
        else if (id == :pair) { _session.start(Session.MODE_PAIR); }
        else if (id == :forget) { _session.forget(); }
    }
}
