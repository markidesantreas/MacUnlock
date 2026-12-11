import Toybox.Lang;
import Toybox.Cryptography;
import Toybox.StringUtil;

// Watch side of the MacUnlock watch protocol. Must match Packages/UnlockKit/Sources/UnlockKit/Watch.swift
// byte for byte; WatchCryptoTests.mc checks the same known answers as WatchTests.swift.
module Proto {
    const VERSION = 1;
    const K_HELLO = 0x01;
    const K_CHALLENGE = 0x02;
    const K_PROOF = 0x03;
    const K_RESULT = 0x04;
    const K_PAIR_HELLO = 0x10;
    const K_PAIR_REPLY = 0x11;
    const K_PAIR_DONE = 0x12;
    const A_UNLOCK = 1;
    const A_LOCK = 2;
    const FRAME_BODY = 16;   // 20-byte writes minus the 4-byte Chunker header

    function ascii(s as String) as ByteArray {
        return StringUtil.convertEncodedString(s, {
            :fromRepresentation => StringUtil.REPRESENTATION_STRING_PLAIN_TEXT,
            :toRepresentation => StringUtil.REPRESENTATION_BYTE_ARRAY
        }) as ByteArray;
    }

    function hex(b as ByteArray) as String {
        return StringUtil.convertEncodedString(b, {
            :fromRepresentation => StringUtil.REPRESENTATION_BYTE_ARRAY,
            :toRepresentation => StringUtil.REPRESENTATION_STRING_HEX
        }) as String;
    }

    function unhex(s as String) as ByteArray {
        return StringUtil.convertEncodedString(s, {
            :fromRepresentation => StringUtil.REPRESENTATION_STRING_HEX,
            :toRepresentation => StringUtil.REPRESENTATION_BYTE_ARRAY
        }) as ByteArray;
    }

    function b64(b as ByteArray) as String {
        return StringUtil.convertEncodedString(b, {
            :fromRepresentation => StringUtil.REPRESENTATION_BYTE_ARRAY,
            :toRepresentation => StringUtil.REPRESENTATION_STRING_BASE64
        }) as String;
    }

    function unb64(s as String) as ByteArray {
        return StringUtil.convertEncodedString(s, {
            :fromRepresentation => StringUtil.REPRESENTATION_STRING_BASE64,
            :toRepresentation => StringUtil.REPRESENTATION_BYTE_ARRAY
        }) as ByteArray;
    }

    function join(parts as Array<ByteArray>) as ByteArray {
        var out = []b;
        for (var i = 0; i < parts.size(); i++) { out = out.addAll(parts[i]); }
        return out;
    }

    function reversed(b as ByteArray) as ByteArray {
        var n = b.size();
        var r = new [n]b;
        for (var i = 0; i < n; i++) { r[i] = b[n - 1 - i]; }
        return r;
    }

    // Garmin keys and secrets are little-endian; the Mac's are big-endian. Reversing each 32-byte half converts.
    function swapHalves(k as ByteArray) as ByteArray {
        return join([reversed(k.slice(0, 32)), reversed(k.slice(32, 64))]);
    }

    function same(a as ByteArray, b as ByteArray) as Boolean {
        if (a.size() != b.size()) { return false; }
        var diff = 0;
        for (var i = 0; i < a.size(); i++) { diff = diff | (a[i] ^ b[i]); }
        return diff == 0;
    }

    function sha256(data as ByteArray) as ByteArray {
        var h = new Cryptography.Hash({:algorithm => Cryptography.HASH_SHA256});
        h.update(data);
        return h.digest();
    }

    function hmac(key as ByteArray, msg as ByteArray) as ByteArray {
        var h = new Cryptography.HashBasedMessageAuthenticationCode({:algorithm => Cryptography.HASH_SHA256, :key => key});
        h.update(msg);
        return h.digest();
    }

    function header(kind as Number) as ByteArray {
        var b = new [2]b;
        b[0] = VERSION;
        b[1] = kind;
        return b;
    }

    // secret = HMAC(shared x-coordinate big-endian, "macunlock-garmin-v1" | macID | watchID)
    function secret(sharedLE as ByteArray, macID as ByteArray, watchID as ByteArray) as ByteArray {
        return hmac(reversed(sharedLE), join([ascii("macunlock-garmin-v1"), macID, watchID]));
    }

    // 6-digit code over both public keys (big-endian raw, Mac first). Long arithmetic: Number is signed 32-bit.
    function code(macKeyGarmin as ByteArray, watchKeyGarmin as ByteArray) as String {
        var d = sha256(join([ascii("macunlock-garmin-code-v1"), swapHalves(macKeyGarmin), swapHalves(watchKeyGarmin)]));
        var n = (d[0].toLong() << 24) | (d[1].toLong() << 16) | (d[2].toLong() << 8) | d[3].toLong();
        return (n % 1000000l).toNumber().format("%06d");
    }

    // The bytes signed after the challenge, and sent in the proof: rssi, then wornSince (u32 big-endian).
    function proofTail(rssi as Number, wornSince as Number) as ByteArray {
        var b = new [5]b;
        b[0] = rssi & 0xFF;
        b[1] = (wornSince >> 24) & 0xFF;
        b[2] = (wornSince >> 16) & 0xFF;
        b[3] = (wornSince >> 8) & 0xFF;
        b[4] = wornSince & 0xFF;
        return b;
    }

    function proofMac(secret as ByteArray, challenge as ByteArray, rssi as Number, wornSince as Number) as ByteArray {
        return hmac(secret, join([challenge, proofTail(rssi, wornSince)]));
    }

    function pairedTag(secret as ByteArray) as ByteArray {
        return hmac(secret, ascii("macunlock-garmin-paired"));
    }

    // Same framing as UnlockKit's Chunker: messageID (u16 BE), index, count, then the body.
    function split(msg as ByteArray, messageID as Number) as Array<ByteArray> {
        var count = (msg.size() + FRAME_BODY - 1) / FRAME_BODY;
        if (count < 1) { count = 1; }
        var frames = [] as Array<ByteArray>;
        for (var i = 0; i < count; i++) {
            var end = (i + 1) * FRAME_BODY;
            if (end > msg.size()) { end = msg.size(); }
            var h = new [4]b;
            h[0] = (messageID >> 8) & 0xFF;
            h[1] = messageID & 0xFF;
            h[2] = i;
            h[3] = count;
            frames.add(h.addAll(msg.slice(i * FRAME_BODY, end)));
        }
        return frames;
    }
}

// Reassembles Chunker frames from the Mac. One message at a time is enough here.
class Reassembler {
    private var _id as Number = -1;
    private var _parts as Array<ByteArray?> = [] as Array<ByteArray?>;
    private var _have as Number = 0;

    function initialize() {}

    // Returns the full message when the last frame arrives, otherwise null.
    function add(frame as ByteArray) as ByteArray? {
        if (frame.size() < 4) { return null; }
        var id = (frame[0] << 8) | frame[1];
        var index = frame[2];
        var count = frame[3];
        if (count == 0 || index >= count) { return null; }
        if (id != _id || _parts.size() != count) {
            _id = id;
            _parts = new [count] as Array<ByteArray?>;
            _have = 0;
        }
        if (_parts[index] == null) { _have++; }
        _parts[index] = frame.slice(4, null);
        if (_have < count) { return null; }
        var out = []b;
        for (var i = 0; i < count; i++) { out = out.addAll(_parts[i] as ByteArray); }
        _id = -1;
        _parts = [] as Array<ByteArray?>;
        return out;
    }
}
