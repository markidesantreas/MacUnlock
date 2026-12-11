import Toybox.Lang;
import Toybox.Cryptography;
import Toybox.Test;

// Known answers shared with Packages/UnlockKit/Tests/UnlockKitTests/WatchTests.swift (spike G3).
// Run: monkeyc -t ..., then monkeydo <prg> fenix847mm -t with the simulator open.
(:test)
module WatchCryptoTests {
    function seq(from as Number) as ByteArray {
        var b = new [32]b;
        for (var i = 0; i < 32; i++) { b[i] = from + i; }
        return b;
    }

    function ids(from as Number) as ByteArray {
        var b = new [16]b;
        for (var i = 0; i < 16; i++) { b[i] = from + i; }
        return b;
    }

    function keyPair(priv as ByteArray) as Cryptography.KeyPair {
        return new Cryptography.KeyPair({:algorithm => Cryptography.KEY_PAIR_ELLIPTIC_CURVE_SECP256R1, :privateKey => priv});
    }

    (:test)
    function pairingMatchesTheMac(logger as Test.Logger) as Boolean {
        var watch = keyPair(seq(1));
        var mac = keyPair(seq(33));
        var macPub = mac.getPublicKey().getBytes() as ByteArray;
        var ka = new Cryptography.KeyAgreement({:protocol => Cryptography.KEY_AGREEMENT_ECDH, :privateKey => watch.getPrivateKey()});
        ka.addKey(Cryptography.createPublicKey(Cryptography.KEY_PAIR_ELLIPTIC_CURVE_SECP256R1 as Cryptography.HashAlgorithm, macPub));
        var secret = Proto.secret(ka.generateSecret(), ids(0xA0), ids(0xB0));
        var code = Proto.code(macPub, watch.getPublicKey().getBytes() as ByteArray);
        logger.debug("secret " + Proto.hex(secret) + " code " + code);
        Test.assertEqual(Proto.hex(secret), "dfc84e0cfbbab8c8291c3aec6d8f014fa81dab9ce87dd16cc6496cdd435fbc45");
        Test.assertEqual(code, "392736");
        Test.assertEqual(Proto.hex(Proto.pairedTag(secret)), "da6f9e61c4ab80f6990688f7763989be0d64a63fc9d7bc12365239517397e6c0");
        return true;
    }

    (:test)
    function proofMatchesTheMac(logger as Test.Logger) as Boolean {
        var secret = Proto.unhex("dfc84e0cfbbab8c8291c3aec6d8f014fa81dab9ce87dd16cc6496cdd435fbc45");
        var challenge = Proto.unhex("0102a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf01c0c1c2c3c4c5c6c7c8c9cacbcccdcecf6b49d20f");
        Test.assertEqual(Proto.hex(Proto.proofMac(secret, challenge, -58, 1799990000)),
                         "60d9903c44d788806aa4c8cab0891fd6013f22187f7ad2142e2eaf15e416a447");
        return true;
    }

    (:test)
    function framesRoundTrip(logger as Test.Logger) as Boolean {
        var msg = Proto.unhex("0102a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf01c0c1c2c3c4c5c6c7c8c9cacbcccdcecf6b49d20f");
        var frames = Proto.split(msg, 0x1234);
        Test.assertEqual(frames.size(), 4);
        Test.assertEqual(frames[0].size(), 20);
        var r = new Reassembler();
        var out = null;
        for (var i = frames.size() - 1; i >= 0; i--) { out = r.add(frames[i]); }   // any order
        Test.assert(out != null && Proto.same(out, msg));
        return true;
    }
}
