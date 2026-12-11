import Toybox.Activity;
import Toybox.ActivityMonitor;
import Toybox.Application;
import Toybox.Lang;
import Toybox.SensorHistory;
import Toybox.Time;

// Is the watch on a wrist, and since when (D32)? Read from the heart-rate history (one sample a minute,
// about 6 hours on the fēnix 8). The Mac refuses the watch if it went on the wrist after the last password.
module Wear {
    const GAP_SAMPLES = 3;      // invalid samples in a row that count as "taken off" (single dropouts are normal)
    const GAP_SECONDS = 300;    // or no samples at all for this long (watch off or rebooted)

    function onWristNow() as Boolean {
        var info = Activity.getActivityInfo();
        return info != null && info.currentHeartRate != null;
    }

    function invalid(d as Numeric or Null) as Boolean {
        return d == null || d == ActivityMonitor.INVALID_HR_SAMPLE;
    }

    // Unix seconds of the end of the last off-wrist gap. When the history shows no gap it carries on from the
    // last check (if the history still reaches back to it), otherwise it says "since the oldest sample".
    // shortcut: a removal shorter than ~3 minutes, or one the history hasn't recorded yet, isn't seen; test T51.
    function wornSince() as Number {
        var now = Time.now().value();
        var prevSince = Application.Storage.getValue("wornSince") as Number?;
        var prevChecked = Application.Storage.getValue("wornChecked") as Number?;
        var it = SensorHistory.getHeartRateHistory({:order => SensorHistory.ORDER_NEWEST_FIRST});
        var newest = null as Number?;
        var oldestValid = null as Number?;
        var lastWhen = null as Number?;
        var run = 0;
        var gap = false;
        var reachedPrev = false;
        for (var s = it.next(); s != null; s = it.next()) {
            var t = s.when.value();
            if (newest == null) { newest = t; }
            if (lastWhen != null && (lastWhen as Number) - t > GAP_SECONDS) { gap = true; break; }
            if (invalid(s.data)) {
                run++;
                if (run >= GAP_SAMPLES) { gap = true; break; }
            } else {
                run = 0;
                oldestValid = t;
            }
            lastWhen = t;
            if (prevChecked != null && t <= prevChecked) { reachedPrev = true; break; }
        }
        var since;
        if (gap || !reachedPrev || prevSince == null) {
            since = oldestValid != null ? oldestValid as Number : now;
        } else {
            since = prevSince as Number;
        }
        Application.Storage.setValue("wornSince", since);
        Application.Storage.setValue("wornChecked", newest != null ? newest : now);
        return since;
    }
}
