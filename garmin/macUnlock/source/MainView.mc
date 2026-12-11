import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;

// Top half: what's happening (the step text doubles as the Bluetooth trace). Bottom half: one Unlock / Lock button.
// Arcs at the edge mark the physical buttons that do something: START (same as the on-screen button) and UP (menu).
class MainView extends WatchUi.View {
    // Button positions on the fēnix 8, in Graphics.drawArc degrees (0 = 3 o'clock, counter-clockwise),
    // from the simulator's device layout: START 30°, UP/MENU 180°.
    private const START_DEG = 30;
    private const MENU_DEG = 180;
    private const ACCENT = 0x2F8FFF;
    private var _session as Session;

    function initialize(session as Session) {
        View.initialize();
        _session = session;
    }

    function buttonLabel() as String {
        if (_session.isBusy()) { return "..."; }
        return _session.macLocked == false ? "Lock" : "Unlock";
    }

    function onUpdate(dc as Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var cx = w / 2;
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        // Top half: title, status, detail.
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.14, Graphics.FONT_XTINY, "MacUnlock", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.29, Graphics.FONT_SMALL, _session.status, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.41, Graphics.FONT_XTINY, _session.detail, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        // Divider between the halves.
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(1);
        dc.drawLine(w * 0.15, h / 2, w * 0.85, h / 2);

        // Bottom half: the button.
        var busy = _session.isBusy();
        var bw = w * 0.56;
        var bh = h * 0.17;
        dc.setColor(busy ? Graphics.COLOR_DK_GRAY : ACCENT, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(cx - bw / 2, h * 0.58, bw, bh, bh / 2);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.58 + bh / 2, Graphics.FONT_MEDIUM, buttonLabel(), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.84, Graphics.FONT_XTINY, "UP for menu", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        // Edge arcs next to the physical buttons.
        var r = cx - 5;
        dc.setPenWidth(6);
        dc.setColor(busy ? Graphics.COLOR_DK_GRAY : ACCENT, Graphics.COLOR_TRANSPARENT);
        dc.drawArc(cx, h / 2, r, Graphics.ARC_COUNTER_CLOCKWISE, START_DEG - 10, START_DEG + 10);
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawArc(cx, h / 2, r, Graphics.ARC_COUNTER_CLOCKWISE, MENU_DEG - 10, MENU_DEG + 10);
        dc.setPenWidth(1);
    }
}
