import Toybox.Application;
import Toybox.Attention;
import Toybox.BluetoothLowEnergy;
import Toybox.Cryptography;
import Toybox.Lang;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

// One run of "find the Mac, connect, then pair / unlock / lock". Every Bluetooth step is shown on screen
// (spike G1: the owner reports where it stops). Failure is safe: any problem ends the run and changes nothing.
class Session extends BluetoothLowEnergy.BleDelegate {
    enum { MODE_UNLOCK, MODE_LOCK, MODE_PAIR }

    var status as String = "";
    var detail as String = "";
    // What the Mac last told us: true locked, false unlocked, null unknown. Picks the button's label.
    var macLocked as Boolean? = null;

    private const SERVICE = "6E1A0001-5B7C-4C1D-9A3E-0D6F2B8C4A10";        // advertised by the Mac; holds the watch characteristics too
    private const WATCH_RX = "6E1A0012-5B7C-4C1D-9A3E-0D6F2B8C4A10";       // Mac -> watch, notify
    private const WATCH_TX = "6E1A0013-5B7C-4C1D-9A3E-0D6F2B8C4A10";       // watch -> Mac, write

    private var _service as BluetoothLowEnergy.Uuid;
    private var _rxUuid as BluetoothLowEnergy.Uuid;
    private var _txUuid as BluetoothLowEnergy.Uuid;
    private var _registered as Boolean = false;
    private var _mode as Number = MODE_UNLOCK;
    private var _running as Boolean = false;
    private var _device as BluetoothLowEnergy.Device?;
    private var _tx as BluetoothLowEnergy.Characteristic?;
    private var _rssi as Number = -127;
    private var _wornSince as Number = 0;
    private var _outbox as Array<ByteArray> = [] as Array<ByteArray>;
    private var _writing as Boolean = false;
    private var _messageID as Number = 0;
    private var _reassembler as Reassembler = new Reassembler();
    private var _timer as Timer.Timer = new Timer.Timer();
    // The link is kept for a minute after a run so the next action skips scan, connect and subscribe.
    private const KEEP_MS = 60000;
    private var _ready as Boolean = false;        // connected and subscribed
    private var _refreshing as Boolean = false;   // reused link, scanning only for a fresh signal reading
    private var _dropping as Boolean = false;     // fallback: waiting for the old link to close before connecting again
    private var _idle as Timer.Timer = new Timer.Timer();
    // Auto-close: seconds without a button press or a status change before the app exits; 0 = never. Saved on the watch.
    static const CLOSE_CHOICES = [0, 30, 60, 120, 300] as Array<Number>;
    private var _close as Timer.Timer = new Timer.Timer();
    // Pairing, memory only until the Mac confirms.
    private var _keyPair as Cryptography.KeyPair?;
    private var _newWatchID as ByteArray?;
    private var _newMacID as ByteArray?;
    private var _newSecret as ByteArray?;

    function initialize() {
        BleDelegate.initialize();
        _service = BluetoothLowEnergy.stringToUuid(SERVICE);
        _rxUuid = BluetoothLowEnergy.stringToUuid(WATCH_RX);
        _txUuid = BluetoothLowEnergy.stringToUuid(WATCH_TX);
        BluetoothLowEnergy.setDelegate(self);
        try {
            BluetoothLowEnergy.registerProfile({
                :uuid => _service,
                :characteristics => [
                    { :uuid => _rxUuid, :descriptors => [BluetoothLowEnergy.cccdUuid()] },
                    { :uuid => _txUuid }
                ]
            });
        } catch (e instanceof BluetoothLowEnergy.ProfileRegistrationException) {
            // Seen in the simulator when the app is relaunched: the profile from the last run is still registered.
            _registered = true;
        }
    }

    function isBusy() as Boolean { return _running; }

    static function isPaired() as Boolean {
        return Application.Storage.getValue("secret") != null;
    }

    function forget() as Void {
        stop();
        Application.Storage.deleteValue("secret");
        Application.Storage.deleteValue("macID");
        Application.Storage.deleteValue("watchID");
        show("Pairing removed", "UP: Pair with Mac");
    }

    function start(mode as Number) as Void {
        if (_running || mode == MODE_PAIR) { stop(); }
        _idle.stop();
        _mode = mode;
        if (mode != MODE_PAIR && !isPaired()) {
            show("Not paired", "UP: Pair with Mac");
            return;
        }
        // Refuse before connecting: an unworn watch never unlocks (D32). Locking needs no check.
        if (mode == MODE_UNLOCK && !Wear.onWristNow()) {
            fail("Not on your wrist", "Put the watch on to unlock");
            return;
        }
        _running = true;
        _timer.start(method(:onTimeout), mode == MODE_PAIR ? 120000 : 20000, false);
        if (_ready && mode == MODE_LOCK) {
            sendHello();
        } else if (_ready) {
            // The live link has no signal reading, and the Mac's near check needs a fresh one: scan for it.
            // If scanning doesn't work while connected, drop the link and do a normal run after 4 s.
            _refreshing = true;
            scan();
            _idle.start(method(:onRefreshTimeout), 4000, false);
        } else {
            if (_registered) { scan(); } else { show("Starting Bluetooth", ""); }
        }
        // Read the heart-rate history while the radio works; every reply arrives as a callback after this returns.
        if (mode != MODE_PAIR) { _wornSince = Wear.wornSince(); }
    }

    function onRefreshTimeout() as Void {
        if (!_running || !_refreshing) { return; }
        _refreshing = false;
        // Scan only after the old link has closed, or its late "disconnected" would end the new connection's run.
        // Up to 1 s, in case no callback comes for a link we closed ourselves.
        _dropping = true;
        show("Reconnecting", "");
        dropLink();
        _idle.start(method(:onDropped), 1000, false);
    }

    function onDropped() as Void {
        if (!_running || !_dropping) { return; }
        _dropping = false;
        _idle.stop();
        scan();
    }

    // Link idle for KEEP_MS: let go of it.
    function onIdle() as Void {
        if (!_running) { stop(); }
    }

    private function dropLink() as Void {
        if (_device != null) { BluetoothLowEnergy.unpairDevice(_device as BluetoothLowEnergy.Device); }
        _device = null;
        _tx = null;
        _ready = false;
    }

    // Ends the run. Keeps the link for KEEP_MS when it works, so the next action is quicker.
    private function endRun(keep as Boolean) as Void {
        if (!keep || !_ready) { stop(); return; }
        _running = false;
        _refreshing = false;
        _timer.stop();
        BluetoothLowEnergy.setScanState(BluetoothLowEnergy.SCAN_STATE_OFF);
        _outbox = [] as Array<ByteArray>;
        _writing = false;
        _reassembler = new Reassembler();
        _idle.stop();
        _idle.start(method(:onIdle), KEEP_MS, false);
    }

    // Ends the run and lets go of the Mac connection. Safe to call twice.
    function stop() as Void {
        _running = false;
        _refreshing = false;
        _dropping = false;
        _timer.stop();
        _idle.stop();
        BluetoothLowEnergy.setScanState(BluetoothLowEnergy.SCAN_STATE_OFF);
        dropLink();
        _outbox = [] as Array<ByteArray>;
        _writing = false;
        _reassembler = new Reassembler();
    }

    function onTimeout() as Void {
        if (!_running) { return; }
        fail(status.equals("Scanning") ? "Mac not found" : "No answer from Mac", "Is the Mac app running?");
    }

    private function scan() as Void {
        show("Scanning", "Looking for the Mac");
        BluetoothLowEnergy.setScanState(BluetoothLowEnergy.SCAN_STATE_SCANNING);
    }

    private function show(s as String, d as String) as Void {
        status = s;
        detail = d;
        WatchUi.requestUpdate();
        armClose();
    }

    static function closeAfter() as Number {
        var v = Application.Storage.getValue("autoClose") as Number?;
        return v != null ? v : 60;
    }

    // Restarts the auto-close countdown; called on every status change and button press.
    function armClose() as Void {
        _close.stop();
        if (closeAfter() > 0) { _close.start(method(:onClose), closeAfter() * 1000, false); }
    }

    // Never mid-run (pairing waits up to 2 minutes for the Mac): try again later; the run's end re-arms it anyway.
    function onClose() as Void {
        if (_running) { armClose(); return; }
        System.exit();   // onStop() closes the Bluetooth link
    }

    private function fail(s as String, d as String) as Void { end(s, d, false, false); }

    private function finish(s as String, d as String) as Void { end(s, d, true, true); }

    // keep: the Mac answered, so the link works and can be reused.
    private function end(s as String, d as String, ok as Boolean, keep as Boolean) as Void {
        endRun(keep);
        show(s, d);
        if (!(Attention has :vibrate)) { return; }
        Attention.vibrate(ok ? [new Attention.VibeProfile(60, 250)]
                             : [new Attention.VibeProfile(50, 150), new Attention.VibeProfile(0, 100), new Attention.VibeProfile(50, 150)]);
    }

    // MARK: Bluetooth callbacks

    function onProfileRegister(uuid as BluetoothLowEnergy.Uuid, st as BluetoothLowEnergy.Status) as Void {
        if (st != BluetoothLowEnergy.STATUS_SUCCESS) { fail("Bluetooth error", "Profile registration failed"); return; }
        _registered = true;
        if (_running) { scan(); }
    }

    function onScanResults(results as BluetoothLowEnergy.Iterator) as Void {
        if (!_running || (_device != null && !_refreshing)) { return; }
        for (var r = results.next() as BluetoothLowEnergy.ScanResult?; r != null; r = results.next() as BluetoothLowEnergy.ScanResult?) {
            if (advertises(r, _service)) {
                _rssi = r.getRssi();
                BluetoothLowEnergy.setScanState(BluetoothLowEnergy.SCAN_STATE_OFF);
                if (_refreshing) {
                    _refreshing = false;
                    _idle.stop();
                    sendHello();
                    return;
                }
                show("Found Mac", _rssi + " dBm, connecting");
                try {
                    _device = BluetoothLowEnergy.pairDevice(r);
                } catch (e) {
                    fail("Connect failed", e.getErrorMessage() != null ? e.getErrorMessage() as String : "");
                }
                return;
            }
        }
    }

    private function advertises(r as BluetoothLowEnergy.ScanResult, uuid as BluetoothLowEnergy.Uuid) as Boolean {
        var it = r.getServiceUuids();
        for (var u = it.next(); u != null; u = it.next()) {
            if ((u as BluetoothLowEnergy.Uuid).equals(uuid)) { return true; }
        }
        return false;
    }

    function onConnectedStateChanged(device as BluetoothLowEnergy.Device, state as BluetoothLowEnergy.ConnectionState) as Void {
        if (state != BluetoothLowEnergy.CONNECTION_STATE_CONNECTED) {
            if (_device == null) { if (_dropping) { onDropped(); } return; }   // a link we already let go of
            if (_running) { fail("Disconnected", ""); } else { stop(); }   // e.g. the Mac went to sleep while idle
            return;
        }
        if (!_running) { return; }
        var svc = device.getService(_service);
        if (svc == null) { fail("No watch service", "Update the Mac app"); return; }
        var rx = svc.getCharacteristic(_rxUuid);
        _tx = svc.getCharacteristic(_txUuid);
        var cccd = rx != null ? rx.getDescriptor(BluetoothLowEnergy.cccdUuid()) : null;
        if (cccd == null || _tx == null) { fail("No watch service", "Update the Mac app"); return; }
        show("Connected", "Subscribing");
        cccd.requestWrite([0x01, 0x00]b);
    }

    function onDescriptorWrite(descriptor as BluetoothLowEnergy.Descriptor, st as BluetoothLowEnergy.Status) as Void {
        if (!_running) { return; }
        if (st != BluetoothLowEnergy.STATUS_SUCCESS) { fail("Subscribe failed", ""); return; }
        _ready = true;
        if (_mode == MODE_PAIR) { sendPairHello(); } else { sendHello(); }
    }

    function onCharacteristicWrite(characteristic as BluetoothLowEnergy.Characteristic, st as BluetoothLowEnergy.Status) as Void {
        if (!_running) { return; }
        if (st != BluetoothLowEnergy.STATUS_SUCCESS) { fail("Send failed", "status " + st); return; }
        _writing = false;
        writeNext();
    }

    function onCharacteristicChanged(characteristic as BluetoothLowEnergy.Characteristic, value as ByteArray) as Void {
        if (!_running) { return; }
        var msg = _reassembler.add(value);
        if (msg != null) { handle(msg); }
    }

    // MARK: Sending (one write at a time, 20 bytes each)

    private function send(msg as ByteArray) as Void {
        _messageID = (_messageID + 1) & 0xFFFF;
        _outbox = _outbox.addAll(Proto.split(msg, _messageID));
        writeNext();
    }

    private function writeNext() as Void {
        if (_writing || _outbox.size() == 0 || _tx == null) { return; }
        var frame = _outbox[0];
        _outbox = _outbox.slice(1, null);
        _writing = true;
        try {
            (_tx as BluetoothLowEnergy.Characteristic).requestWrite(frame, {:writeType => BluetoothLowEnergy.WRITE_TYPE_WITH_RESPONSE});
        } catch (e) {
            fail("Send failed", "exception: " + e.getErrorMessage());
        }
    }

    // MARK: Protocol

    private function stored(key as String) as ByteArray {
        return Proto.unb64(Application.Storage.getValue(key) as String);
    }

    private function sendHello() as Void {
        show(_mode == MODE_LOCK ? "Locking" : "Unlocking", "Asking the Mac");
        var a = new [1]b;
        a[0] = _mode == MODE_LOCK ? Proto.A_LOCK : Proto.A_UNLOCK;
        send(Proto.join([Proto.header(Proto.K_HELLO), stored("watchID"), a]));
    }

    private function sendPairHello() as Void {
        _keyPair = new Cryptography.KeyPair({:algorithm => Cryptography.KEY_PAIR_ELLIPTIC_CURVE_SECP256R1});
        _newWatchID = Cryptography.randomBytes(16);
        show("Pairing", "Waiting for the Mac");
        send(Proto.join([Proto.header(Proto.K_PAIR_HELLO), _newWatchID as ByteArray,
                         (_keyPair as Cryptography.KeyPair).getPublicKey().getBytes() as ByteArray]));
    }

    private function handle(msg as ByteArray) as Void {
        if (msg.size() < 2 || msg[0] != Proto.VERSION) { return; }
        var kind = msg[1];
        if (kind == Proto.K_RESULT && msg.size() == 3) {
            handleResult(msg[2]);
        } else if (kind == Proto.K_CHALLENGE && msg.size() == 55 && _mode != MODE_PAIR) {
            handleChallenge(msg);
        } else if (kind == Proto.K_PAIR_REPLY && msg.size() == 82 && _mode == MODE_PAIR && _keyPair != null) {
            handlePairReply(msg);
        } else if (kind == Proto.K_PAIR_DONE && msg.size() == 34 && _newSecret != null) {
            handlePairDone(msg);
        }
    }

    // Answer only a challenge for this watch, from the paired Mac, for the action we asked for.
    private function handleChallenge(msg as ByteArray) as Void {
        var action = _mode == MODE_LOCK ? Proto.A_LOCK : Proto.A_UNLOCK;
        if (!Proto.same(msg.slice(2, 18), stored("macID")) || !Proto.same(msg.slice(18, 34), stored("watchID")) || msg[34] != action) {
            return;
        }
        show(status, "Proving it's this watch");
        send(Proto.join([Proto.header(Proto.K_PROOF), stored("watchID"), Proto.proofTail(_rssi, _wornSince),
                         Proto.proofMac(stored("secret"), msg, _rssi, _wornSince)]));
    }

    private function handlePairReply(msg as ByteArray) as Void {
        var macKey = msg.slice(18, 82);
        try {
            var ka = new Cryptography.KeyAgreement({:protocol => Cryptography.KEY_AGREEMENT_ECDH,
                                                    :privateKey => (_keyPair as Cryptography.KeyPair).getPrivateKey()});
            ka.addKey(Cryptography.createPublicKey(Cryptography.KEY_PAIR_ELLIPTIC_CURVE_SECP256R1 as Cryptography.HashAlgorithm, macKey));
            _newMacID = msg.slice(2, 18);
            _newSecret = Proto.secret(ka.generateSecret(), _newMacID as ByteArray, _newWatchID as ByteArray);
            var myKey = (_keyPair as Cryptography.KeyPair).getPublicKey().getBytes() as ByteArray;
            show(Proto.code(macKey, myKey), "Same code on the Mac? Confirm there");
        } catch (e) {
            fail("Pairing failed", "Bad key from Mac");
        }
    }

    // The Mac proves it derived the same secret; only then is anything saved.
    private function handlePairDone(msg as ByteArray) as Void {
        if (!Proto.same(msg.slice(2, 34), Proto.pairedTag(_newSecret as ByteArray))) {
            fail("Pairing failed", "Codes didn't match");
            return;
        }
        Application.Storage.setValue("secret", Proto.b64(_newSecret as ByteArray));
        Application.Storage.setValue("macID", Proto.b64(_newMacID as ByteArray));
        Application.Storage.setValue("watchID", Proto.b64(_newWatchID as ByteArray));
        _keyPair = null;
        _newSecret = null;
        finish("Paired", "Press START to unlock");
    }

    private function handleResult(code as Number) as Void {
        if (_mode == MODE_PAIR) {
            fail("Pairing cancelled", "on the Mac");
            return;
        }
        var texts = [
            ["Unlocked", ""],
            ["Locked", ""],
            ["Password needed", "Type it on the Mac once"],
            ["Rejected", "Pair again if this repeats"],
            ["Watch locked out", "Type the Mac password"],
            ["Too far", "Move closer (" + _rssi + " dBm)"],
            ["Mac not locked", ""],
            ["Unlock failed", "See the Mac menu"],
            ["Not paired", "Pair again from the menu"],
            ["Watch came off", "Type the Mac password once"]
        ];
        if (code < 0 || code >= texts.size()) { fail("Unknown reply", ""); return; }
        var t = texts[code] as Array<String>;
        if (code == 0 || code == 6) { macLocked = false; }
        else if (code == 1 || code == 2 || code == 5 || code == 9) { macLocked = true; }
        end(t[0], t[1], code <= 1, true);
    }
}
